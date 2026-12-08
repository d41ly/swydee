<#
.SYNOPSIS
  Extract every data piece from a Swydo shared report (swy.do/shares/<KEY>) into ONE
  timestamped, self-describing JSON file. No browser required.
.DESCRIPTION
  Resolves the share link -> mints a JWT -> opens a websocket for a socketId ->
  queries report structure -> pulls every widget's fields + data (paginated, with
  cache-warm retry + reconciliation) -> normalizes everything into a single document
  and writes it as  <OutDir>\YYYY-MM-DD-HH-MM-SS-<report-slug>.json.
  Handles password-protected shares. Windows PowerShell 5.1+ / .NET only.

  OUTPUT SCHEMA (schemaVersion 3; v2 differs only by the absence of the additive keys below):
    {
      "meta":   { tool, schemaVersion:3, extractedAt, shareUrl, shareKey, reportId,
                  widgetCount, dataWidgets, unitBasis:[providers units were inferred for], warnings[] },
      "report": { name, subtitle, orientation, client, author{name,email}, team,
                  dateRange, compareDateRange, sections[{id,name}], custom },
      "widgets":[ {
          id, visual, kind ("data"|"text"|"pageBreak"|"manualKpi"|"unknown"),
          section, title, provider, providers[{id,name}],
          // kind=="text":      text
          // manualKpiOptions present (any kind): manualKpi{value,compareValue}
          // kind=="data":      comparisonFormat, currencyCode, target{value}(if a goal is set),
          //                    dimensions[names], metrics[{name,id,unit?}],
          //                    rows[{ kind, dimensions{name->label}, metrics{name->{current,compare}} }]
          raw   // ALWAYS: the untouched GraphQL widget node (lossless for everything queried)
      } ]
    }
  UNITS: values are RAW. metric.unit is a SCALE hint, present only for providers whose
  convention is verified (google-adwords, facebook-ads): "micros" => divide by 1e6 to reach
  the base unit (currency OR e.g. seconds -- use currencyCode to know if it is money);
  "fraction" => multiply by 100 for a percentage. unit ABSENT => render raw (never convert).
.PARAMETER DefineOnly
  Define functions and return WITHOUT running (for dot-sourcing in tests).
.EXAMPLE
  .\Get-SwydoReport.ps1 -ShareUrl https://swy.do/shares/<KEY> -OutDir .\extractions -Secret 123
#>
param(
  [string]$ShareUrl,
  [string]$OutDir = ".\extractions",
  [string]$Secret = "",
  [int]$PageSize = 500,
  [switch]$Trend,            # opt-in: pull a wide per-provider monthly history (cumulative-trend feature)
  [string]$CacheDir = "",    # ceiling-probe cache location; default %LOCALAPPDATA%\swydee\ceilings (NOT OutDir)
  [string[]]$Platform,       # optional provider-id filter (repeatable or comma-list); pull ONLY these providers
  [int]$MaxWaitSec = 90,     # per-widget wall-clock budget for Swydo to answer (EXTR-aPatientHarvest-1 S9)
  [int]$MaxTotalWaitSec = 420, # whole-run waiting budget; the run stops fetching when it is spent
  [switch]$ProbeFields,      # opt-in (ANLZ-aUniformLattice-2 D9): record meta.fieldProbe. OFF by default so
                             # the default extraction path gains no network call and no wall clock.
  [string]$Period = "",      # EXTR-aPrevPass-1: 'YYYY-MM' - report on this calendar month whatever range the
                             # dashboard is saved with (it is replaced by a STATIC month at the fetch site)
  [switch]$NoPreviousPass,   # EXTR-aPrevPass-1: skip the separate previous-period pull (rows that exist only
                             # in the comparison window are then INVISIBLE - use only to diagnose a slow run)
  [switch]$DefineOnly
)
$ErrorActionPreference = "Stop"
# ANLZ-aCandidTally-1 S1/B3: the row-map key space is single-sourced. This dot-source sits ABOVE the
# -DefineOnly guard below because the normalize pass consumes Get-UniqKeySeq and Uniq-Key.
. "$PSScriptRoot\_KeySpace.ps1"

# ============================ function definitions ============================
$script:ct  = [Threading.CancellationToken]::None
$script:buf = [byte[]]::new(1048576)
# EXTR-aPatientHarvest-1 S1: the pending ReceiveAsync lives HERE, across calls. Abandoning it on a
# timed-out slice is what made the shipped extractor blind: the next frame completed the orphaned
# task into $script:buf with nobody reading .Result, so it was consumed and lost, and the following
# ReceiveAsync was refused by ClientWebSocket (one outstanding receive only) into a bare catch{}.
# Measured: shipped shape saw 0 of 5 kind:3 frames, this shape saw 5 of 5, same cold workload.
$script:pendingRecv        = $null
$script:outstandingComputes = 0    # widgets that ended with no verdict; their compute may still land
$script:reconnects          = 0
$script:totalWaitedMs       = 0
$script:budgetExhausted     = $false
$script:httpTimeoutSec      = 30   # PS 5.1 applies NO default (measured 721 s against a black hole)
$script:sendWaitMs          = 10000
$script:fetchPlan           = $null
# NOT named $script:maxTotalWaitSec: PS variable names are case-insensitive at one scope, so that
# name IS the [int]$MaxTotalWaitSec param, and initialising it to $null coerced the param to 0 -
# which made every widget start with an already-exhausted run budget.
$script:runWaitCapSec       = $null

# Clear every piece of cross-widget fetch state. The run body calls this once at start; suites call
# it in setup so no case inherits another's pending receive or budget.
function Reset-FetchState {
  $script:pendingRecv         = $null
  $script:outstandingComputes = 0
  $script:reconnects          = 0
  $script:totalWaitedMs       = 0
  $script:budgetExhausted     = $false
}

# --- auth / GraphQL (reference $key/$Secret/$script:jwt at call time) ---
function Mint-Jwt {
  $basic = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$script:key`:$Secret"))
  $j = (Invoke-RestMethod "https://vesting.swydo.com/jwt/share" -TimeoutSec $script:httpTimeoutSec -Headers @{authorization="Basic $basic"}).jwt
  if (-not $j) { throw "JWT mint failed (bad key or secret?)" }
  return $j
}
# An OBJECT, never a JSON string: a caller that forgets to branch faults loudly at ConvertFrom-Json
# instead of quietly parsing to nulls and looking like an empty widget.
function New-FetchFailure($reason,$attempts,$lastError){
  return [pscustomobject]@{ __fetchFailed=$true; reason=[string]$reason; attempts=[int]$attempts; lastError=[string]$lastError }
}
function Test-FetchFailed($r){
  if($null -eq $r){ return $false }
  if($r -is [string]){ return $false }
  if($null -eq $r.PSObject){ return $false }
  return ($null -ne $r.PSObject.Properties['__fetchFailed'])
}
# The body of a non-2xx response, from the web cmdlet's ErrorRecord. PS 5.1 drains the response
# stream before it throws and parks the body in ErrorDetails.Message, so the stream read is only the
# fallback (EXTR-aStrictSchema-1). Returns '' when neither source has a body; never throws.
function Get-HttpErrorBody($errRec,$resp){
  $txt = ''
  try { if ($errRec -and $errRec.ErrorDetails -and $errRec.ErrorDetails.Message) { $txt = [string]$errRec.ErrorDetails.Message } } catch { $txt = '' }
  if (-not $txt -and $resp) {
    try {
      $st = $resp.GetResponseStream()
      try { if ($st.CanSeek) { $st.Position = 0 } } catch {}
      $txt = [string](New-Object IO.StreamReader($st)).ReadToEnd()
    } catch { $txt = '' }
  }
  return $txt
}
function Invoke-GQL($q,$vars,[switch]$NoRetry){
  if ((((Get-Date) - $script:jwtAt).TotalSeconds) -gt 500) { $script:jwt = Mint-Jwt; $script:jwtAt = Get-Date }
  $maxTries = 3; if($NoRetry){ $maxTries = 1 }
  $body = @{query=$q; variables=$vars} | ConvertTo-Json -Compress -Depth 40
  $lastErr = ''
  $reminted = $false    # hoisted: one 401 re-mint per call, never a re-mint loop
  for($try=1; $try -le $maxTries; $try++){
    try {
      $content = (Invoke-WebRequest "https://graphql.swydo.com" -Method Post -UseBasicParsing -TimeoutSec $script:httpTimeoutSec `
              -Headers @{authorization="Bearer $script:jwt"; "content-type"="application/json"} -Body $body).Content
      # An empty 200 body parses to $null and would read as "no rows yet": a fault, never an empty widget.
      if ($content) { return $content }
      $lastErr = 'empty response body (HTTP 200)'
    } catch {
      $errRec = $_
      $lastErr = [string]$errRec.Exception.Message
      $resp = $null; try { $resp = $errRec.Exception.Response } catch {}
      if ($resp) {
        $code = 0; try { $code = [int]$resp.StatusCode } catch {}
        if ($code -eq 401 -and -not $reminted) {
          $reminted = $true
          try { $script:jwt = Mint-Jwt; $script:jwtAt = Get-Date; continue } catch { $lastErr = [string]$_.Exception.Message }
        }
        # EXTR-aStrictSchema-1: this used to read only the drained stream and got '', which the fetch
        # loop mistook for a widget still computing - when Swydo dropped socketId from Widget.fields on
        # 2026-10-06, every data widget of a populated report waited out its budget as "incomplete".
        $bodyTxt = Get-HttpErrorBody $errRec $resp
        # A validation failure means our query no longer matches Swydo's schema. No retry or wait can
        # fix that, so end the run with Swydo's own message instead of N silent budget exhaustions.
        if ($bodyTxt -match 'GRAPHQL_VALIDATION_FAILED') {
          $msgs = @()
          try { $msgs = @(@(($bodyTxt | ConvertFrom-Json).errors) | ForEach-Object { if ($_.extensions.originalMessage) { [string]$_.extensions.originalMessage } else { [string]$_.message } }) } catch {}
          $msgs = @($msgs | Where-Object { $_ })
          if (@($msgs).Count -eq 0) { $msgs = @(([string]$bodyTxt).Substring(0, [math]::Min(300, ([string]$bodyTxt).Length))) }
          throw ("Swydo rejected the GraphQL query (HTTP " + $code + ", GRAPHQL_VALIDATION_FAILED): " + ((@($msgs) | Sort-Object -Unique) -join ' | ') + " -- the Swydo API has changed; update the query in Get-SwydoReport.ps1")
        }
        # A 4xx JSON body (GraphQL errors) is DATA, not a transport fault. Anything else - a 5xx or
        # 429, an HTML gateway page, an empty body - is retryable: returned as data it would make the
        # caller's ConvertFrom-Json throw and end the run over a transient upstream hiccup.
        $isJson = $false
        if ($bodyTxt) { try { [void]($bodyTxt | ConvertFrom-Json); $isJson = $true } catch { $isJson = $false } }
        if ($isJson -and $code -ge 400 -and $code -lt 500 -and $code -ne 429) { return $bodyTxt }
        if (-not $bodyTxt) { $lastErr = ('HTTP ' + $code + ' with empty body') }
        elseif (-not $isJson) { $lastErr = ('HTTP ' + $code + ' with a non-JSON body') }
        else { $lastErr = ('HTTP ' + $code) }
      }
    }
    if($try -lt $maxTries){ Start-Sleep -Milliseconds ([int]([math]::Pow(2,$try) * 250)) }
  }
  # Startup calls (share page, structure query) opt out of retry AND keep failing loudly: a bad link
  # must not degrade into a half-empty document.
  if($NoRetry){ throw ("transport fault after " + $maxTries + " attempt(s): " + $lastErr) }
  return (New-FetchFailure 'transport' $maxTries $lastErr)
}

# --- websocket (live socketId for cache-miss pushes) ---
function Ws-Send($o){
  try{
    if($null -eq $script:ws){ return $false }
    $b=[Text.Encoding]::UTF8.GetBytes(($o|ConvertTo-Json -Compress -Depth 10))
    $t=$script:ws.SendAsync([ArraySegment[byte]]::new($b),'Text',$true,$script:ct)
    return [bool]$t.Wait($script:sendWaitMs)
  }catch{ return $false }
}
# S1. The slot is cleared ONLY when the task's Result has been read, or the task ended
# Faulted/Canceled, or the peer sent Close. A timed-out slice keeps it pending so the frame that
# arrives next is still delivered to the NEXT call rather than vanishing.
function Ws-Recv($ms){
  try {
    if($null -eq $script:pendingRecv){
      if($null -eq $script:ws){ return $null }
      $seg=[ArraySegment[byte]]::new($script:buf)
      $script:pendingRecv = $script:ws.ReceiveAsync($seg,$script:ct)
    }
    $t = $script:pendingRecv
    if($t.Wait($ms)){
      $r = $t.Result
      $script:pendingRecv = $null
      if($r.MessageType -eq 'Close'){ return $null }
      return [Text.Encoding]::UTF8.GetString($script:buf,0,$r.Count)
    }
    if($t.IsFaulted -or $t.IsCanceled){ $script:pendingRecv = $null }
  } catch {
    $script:pendingRecv = $null
  }
  return $null
}
# Returns $true only with a socketId in hand. Never throws into a bare catch{}: the caller decides
# whether a dead socket ends the widget or the run.
function Connect-Ws {
  $script:pendingRecv = $null      # FIRST: a task from the dead socket must never be re-awaited
  $script:socketId    = $null
  $plan = $script:fetchPlan
  if($null -eq $plan){ $plan = Get-FetchPlan $null }
  try { if($script:ws){ $script:ws.Dispose() } } catch {}
  $script:ws = $null
  try {
    $w=[System.Net.WebSockets.ClientWebSocket]::new()
    $w.Options.KeepAliveInterval=[TimeSpan]::FromSeconds(15)
    $t=$w.ConnectAsync([Uri]"wss://ws.swydo.com",$script:ct)
    if(-not $t.Wait([int]$plan.handshakeMs)){ return $false }
    $script:ws=$w
  } catch { return $false }
  if(-not (Ws-Send @{kind=1; payload=@{}})){ return $false }
  $sw=[Diagnostics.Stopwatch]::StartNew()
  while($sw.ElapsedMilliseconds -lt [int]$plan.handshakeMs){
    $m=Ws-Recv ([int]$plan.sliceMs)
    if($m){ try{ $o=$m|ConvertFrom-Json; if($o.kind -eq 2){ $script:socketId=$o.payload.socketId; break } }catch{} }
  }
  $sw.Stop()
  $script:totalWaitedMs = $script:totalWaitedMs + [int]$sw.ElapsedMilliseconds
  return ($null -ne $script:socketId)
}
# Reconnect and account for it. A new socketId ORPHANS any compute still running for the old one,
# which is exactly what makes positional frame attribution safe across a widget boundary.
function Reset-Socket {
  $plan = $script:fetchPlan
  if($null -eq $plan){ $plan = Get-FetchPlan $null }
  if($script:reconnects -ge [int]$plan.maxReconnects){ return $false }
  $script:reconnects = $script:reconnects + 1
  if(Connect-Ws){ $script:outstandingComputes = 0; return $true }
  return $false
}
# Drain frames already buffered so a leftover verdict is not read as the next widget's answer.
# drainSliceMs must be NON-ZERO: Task.Wait(0) returns false on a frame already sitting in the OS
# buffer, which would silently turn the drain into a no-op.
function Drain-Ws($plan){
  if($null -eq $plan){ $plan = Get-FetchPlan $null }
  $n=0
  while($n -lt 200){
    $m = Ws-Recv ([int]$plan.drainSliceMs)
    if(-not $m){ break }
    $n++
    try{ $o=$m|ConvertFrom-Json; if($o.kind -eq 4){ [void](Ws-Send @{kind=5;payload=@{socketId=$script:socketId}}) } }catch{}
  }
  return $n
}
# Read until THIS request's verdict lands or the slice budget runs out. kind:3 carries the verdict
# (RESOLVED = data ready, REJECTED = out of range and never coming); kind:4 is a keepalive.
function Wait-WidgetVerdict($budgetMs,$plan){
  if($null -eq $plan){ $plan = Get-FetchPlan $null }
  $sw=[Diagnostics.Stopwatch]::StartNew()
  $verdict=$null
  while($sw.ElapsedMilliseconds -lt [int]$budgetMs){
    $m = Ws-Recv ([int]$plan.sliceMs)
    if($m){
      $o=$null; try{ $o=$m|ConvertFrom-Json }catch{}
      if($o){
        if($o.kind -eq 3){ $verdict = [string]$o.payload.status; break }
        if($o.kind -eq 4){ [void](Ws-Send @{kind=5;payload=@{socketId=$script:socketId}}) }
      }
    }
  }
  $sw.Stop()
  $script:totalWaitedMs = $script:totalWaitedMs + [int]$sw.ElapsedMilliseconds
  return @{ verdict=$verdict; waitedMs=[int]$sw.ElapsedMilliseconds }
}

# --- pure helpers ---
# Every knob the fetch state machine turns, in ONE place, so a suite can assert the schedule without
# sleeping and a future retune never has to touch the state machine.
function Get-FetchPlan($maxWaitSec){
  $m = 90
  if($null -ne $maxWaitSec){ try { $m = [int]$maxWaitSec } catch { $m = 90 } }
  if($m -lt 1){ $m = 1 }
  return [ordered]@{
    maxWaitSec         = $m
    sliceMs            = 500     # one websocket read slice
    pollEveryMs        = 3000    # fallback re-query cadence when no frame arrives
    drainSliceMs       = 50      # non-zero on purpose; Wait(0) would no-op the drain
    handshakeMs        = 15000   # bound on connect + kind:2 discovery
    quietFallbackMs    = 6000
    minFallbackQueries = 3
    retryUnsettledOnce = $true   # the silent band is transient: 37mo went silent 30 s, then REJECTED in 49 ms
    maxReconnects      = 3
    transportRetries   = 3
    # A verdict is attributed positionally, so a LATE verdict from the previous widget can be read as
    # this one's. Observed live: widgets with data were being marked empty-resolved off a stale frame.
    # Before believing "resolved but empty", wait one more window: this widget's OWN verdict will
    # arrive if its compute is still running. Costs one extra wait+query on genuinely empty widgets.
    emptyConfirms      = 1
    # Ceiling probes are cheap and are EXPECTED to be refused: a refusal measured 44-260 ms and a
    # resolve 1.2-3.4 s, so a probe never needs the full per-widget budget. Without this the
    # unsettled band (measured at 37 and 39 months) burns 90 s twice per rung, and a trend run spends
    # most of its whole-run budget re-deciding a ceiling it already knows.
    probeMaxWaitSec    = 10
  }
}
# The four-state classifier. $outstandingComputes guards the one window positional attribution cannot
# cover: a verdict from a widget that already timed out can arrive during the NEXT widget's wait, and
# reading it as "resolved, no rows" would turn a real gap into a silent "genuinely empty".
function Get-WidgetOutcome($verdict,$rows,$budgetLeftMs,$outstandingComputes){
  $n = 0;   if($null -ne $rows){ try { $n = [int]$rows } catch { $n = 0 } }
  $out = 0; if($null -ne $outstandingComputes){ try { $out = [int]$outstandingComputes } catch { $out = 0 } }
  $v = ''
  if($null -ne $verdict){ $v = ([string]$verdict).ToUpperInvariant() }
  if($n -gt 0){ return 'filled' }
  if($v -eq 'REJECTED'){ return 'rejected' }
  if($v -eq 'RESOLVED'){
    if($out -gt 0){ return 'incomplete' }
    return 'empty-resolved'
  }
  return 'incomplete'
}
# Build the whole additive meta block from the per-widget outcome records. Pure, and defined above the
# -DefineOnly return, so the completeness contract is assertable offline instead of living in run-body
# code no suite can reach.
function Get-ExtractionCompleteness($outcomes,$plan,$budgetState){
  $inc=[System.Collections.ArrayList]@()
  foreach($o in @($outcomes)){
    if($null -eq $o){ continue }
    $st = [string]$o.outcome
    # 'rejected' on the report path is a refusal of the report's OWN configured range: a real fault,
    # not an expected answer (owner fork 3, 2026-08-04).
    if($st -ne 'incomplete' -and $st -ne 'rejected'){ continue }
    $reason = [string]$o.reason
    if(-not $reason){ $reason = 'budget-exhausted' }
    if($st -eq 'rejected'){ $reason = 'rejected' }
    $row=[ordered]@{ id=$o.id; visual=$o.visual; reason=$reason
                     waitedMs=[int]$o.waitedMs; lastVerdict=$o.lastVerdict; queries=[int]$o.queries }
    if([int]$o.pagesFetched -gt 0){ $row.pagesFetched=[int]$o.pagesFetched }
    if($o.endCursor){ $row.endCursor=[string]$o.endCursor }
    [void]$inc.Add($row)
  }
  $mw = 90; $mt = 420
  if($plan -and $null -ne $plan.maxWaitSec){ $mw = [int]$plan.maxWaitSec }
  $tw = 0; $bx = $false
  if($budgetState){
    if($null -ne $budgetState.maxTotalWaitSec){ $mt = [int]$budgetState.maxTotalWaitSec }
    if($null -ne $budgetState.totalWaitedMs){ $tw = [int]$budgetState.totalWaitedMs }
    if($null -ne $budgetState.budgetExhausted){ $bx = [bool]$budgetState.budgetExhausted }
  }
  return [ordered]@{
    extractionComplete = (@($inc).Count -eq 0)
    incompleteWidgets  = @($inc)     # @()-wrapped: a lone null must never read as one entry
    fetchBudget        = [ordered]@{ maxWaitSec=$mw; maxTotalWaitSec=$mt; totalWaitedMs=$tw; budgetExhausted=$bx }
  }
}
# Whether a trend probe result is admissible evidence about the history ceiling.
function Test-CeilingStillValid($probeResult,$minRun){
  if($null -eq $probeResult){ return $false }
  if([string]$probeResult.state -ne 'has-months'){ return $false }
  return (Test-TrailingContiguous $probeResult.months $minRun)
}
# @($null).Count is 1, so a null edge list would read as ONE row and classify an empty widget as
# 'filled'. Every rowcount in this file goes through here.
function Count-Edges($obj){
  if($null -eq $obj){ return 0 }
  $e = $null
  try { $e = $obj.data.widget.data.edges } catch { return 0 }
  if($null -eq $e){ return 0 }
  return @($e).Count
}
function Get-RunBudgetLeftMs {
  if($null -eq $script:runWaitCapSec){ return 2147483647 }
  $left = ([int]$script:runWaitCapSec * 1000) - [int]$script:totalWaitedMs
  if($left -lt 0){ $left = 0 }
  return [int]$left
}
function DimName($c){
  if($null -eq $c){ return $null }
  if($c -is [string]){ return $c }
  $cands=@()
  foreach($p in $c.PSObject.Properties){ $v=$p.Value; if($v -is [string] -and $v -match '[A-Za-z]' -and $v.Length -lt 160 -and $v -notmatch '^https?://' -and $v -notmatch '^[\w-]+/\d+$'){ $cands+=@{k=$p.Name;v=$v} } }
  if($cands.Count -eq 0){ return "(group)" }
  $named=@($cands | Where-Object {$_.k -match 'name|text|keyword|title'}); if($named.Count -gt 0){ return $named[0].v }
  return $cands[-1].v
}
# Unit is a SCALE hint. micros = /1e6 to base unit (money OR e.g. seconds); fraction = *100.
# Only inferred for verified providers; _micros$ is a universal scale marker. Never guesses for others.
function Unit-Of($id){
  if($null -eq $id){ return $null }
  if($id -match '(_|:)micros$'){ return 'micros' }
  $prov = ($id -split ':')[0]
  if($prov -eq 'google-adwords' -or $prov -eq 'facebook-ads'){
    if($id -match 'cost_micros|average_cpc|average_cpm|cost_per_conversion|costPerActionType|(^|:)cost_per|(:)(spend|cpc|cpm)$'){ return 'micros' }
    if($id -match '(:|_)ctr$|ctrLink|_rate$|impression_share|lost_is'){ return 'fraction' }
  }
  return $null
}
# ANLZ-aUniformLattice-2 D1: pair every pulled widget with ITS OWN fetch outcome and its document
# ordinal. $script:lastFetchOutcome is a single slot holding the LAST widget's record by the time the
# normalize pass runs, and indexing $script:outcomes positionally aligns with $wids only by accident.
# Pairing on the record's own id is the only form that survives a `continue` in the fetch loop.
# A widget with no record gets $null rather than a guess. Pure; -DefineOnly testable.
function Build-WidgetInputs($wids,$fetched,$outcomes){
  $byId=@{}
  foreach($o in @($outcomes)){ if($null -ne $o -and $o.id){ if(-not $byId.ContainsKey([string]$o.id)){ $byId[[string]$o.id]=$o } } }
  $out=@(); $arr=@($wids)
  for($i=0;$i -lt $arr.Count;$i++){
    $w=$arr[$i]; $wid=[string]$w.id
    $obj=$null; if($fetched -and $fetched.ContainsKey($wid)){ $obj=$fetched[$wid] }
    $oc=$null;  if($byId.ContainsKey($wid)){ $oc=$byId[$wid] }
    $out += ,([ordered]@{ wmeta=$w; obj=$obj; outcome=$oc; index=$i })
  }
  return ,@($out)
}
# ANLZ-aUniformLattice-2 D4: a row identity unique WITHIN a widget by construction. Ordinal first,
# because Row-Label's fallback is the shared string '(group)' and a label-only key would collide.
# The separator escape is a literal .Replace, NOT -replace: `-replace '|','/'` reads | as regex
# alternation and injects / between every character (measured).
function Get-RowKey($ordinal,$dimValues){
  $vals=@($dimValues)
  if($vals.Count -eq 0){ return [string]$ordinal }
  $esc=@($vals | ForEach-Object { ([string]$_).Replace('|','/') })
  return ([string]$ordinal + '|' + ($esc -join '|'))
}
function Flatten-Text($node){
  if($null -eq $node){ return "" }
  if($node.type -eq 'text'){ return [string]$node.text }
  $inner=""; if($node.content){ foreach($c in $node.content){ $inner += (Flatten-Text $c) } }
  switch($node.type){
    'heading'   { return "`n$inner`n" }
    'paragraph' { return "$inner`n" }
    'listItem'  { return "- $inner" }
    default     { return $inner }
  }
}

# --- data fetch: cache-warm retry on page 1, then paginate ---
$script:baseQ='query($sid:ID!,$dr:DateRange!,$cp:ComparePeriod!,$after:String){widget(id:"__ID__"){id content comparisonFormat visual{id} displayOptions{title} widgetTemplate{id linked} target{value} dateRange manualKpiOptions{value compareValue} source{id name parts{id provider{id name} dataSource{id}}} metrics:fields(type:METRIC){edges{node{id name}}} dims:fields(type:DIMENSION){edges{node{id name}}} data(first:__N__,after:$after,socketId:$sid,referenceDateRange:$dr,referenceCompareDate:$cp){edges{node}pageInfo{hasNextPage endCursor}}}}'
# Budgeted, verdict-driven fetch. Returns the GraphQL object exactly as before; the per-widget
# outcome record is left in $script:lastFetchOutcome for the caller to collect (probe and discovery
# callers deliberately do NOT collect it - a REJECTED probe is the answer they wanted).
# NOTE the signature: the old attempt-count positional slot is REMOVED, not repurposed, so a
# leftover `Fetch-Widget $w 5` would bind 5 to $dr and fail loudly rather than mean a 5 s budget.
function Fetch-Widget($w, $dr, $cp, $opt){
  if($null -eq $dr){ $dr = $script:dr }   # default = report range (default extraction path unchanged)
  if($null -eq $cp){ $cp = $script:cp }
  $plan = $null; $myMaxWait = $null
  if($opt){
    if($opt.plan){ $plan = $opt.plan }
    if($null -ne $opt.maxWaitSec){ $myMaxWait = $opt.maxWaitSec }
  }
  if($null -eq $plan){ $plan = $script:fetchPlan }
  if($null -eq $plan){ $plan = Get-FetchPlan $myMaxWait }
  if($null -eq $myMaxWait){ $myMaxWait = $plan.maxWaitSec }

  $q = $script:baseQ -replace '__ID__',$w.id -replace '__N__',"$PageSize"
  $needData = $w.visual -notin @('TEXT','PAGE_BREAK')
  $st = [ordered]@{ id=$w.id; visual=$w.visual; outcome='filled'; reason=$null
                    waitedMs=0; lastVerdict=$null; queries=0; pagesFetched=0; endCursor=$null
                    truncated=$false; hasNextPage=$false }

  $runLeft = Get-RunBudgetLeftMs
  if($needData -and $runLeft -le 0){
    $script:budgetExhausted = $true
    $st.outcome='incomplete'; $st.reason='run-budget-exhausted'
    $script:outstandingComputes = $script:outstandingComputes + 1
    $script:lastFetchOutcome = $st
    return $null
  }
  if($needData -and $null -eq $script:socketId){
    if(-not (Reset-Socket)){
      $st.outcome='incomplete'; $st.reason='socket-lost'
      $script:lastFetchOutcome = $st
      return $null
    }
  }
  if($needData){ [void](Drain-Ws $plan) }

  $budgetMs = [int][math]::Min([double]([int]$myMaxWait * 1000), [double]$runLeft)
  $sw=[Diagnostics.Stopwatch]::StartNew()
  $obj=$null; $rows=0; $verdict=$null; $failed=$false; $confirms=0
  $maxConfirms = 1; if($null -ne $plan.emptyConfirms){ $maxConfirms = [int]$plan.emptyConfirms }
  while($true){
    $raw = Invoke-GQL $q @{sid=$script:socketId;dr=$dr;cp=$cp;after=$null}
    $st.queries = $st.queries + 1
    if(Test-FetchFailed $raw){ $failed=$true; $st.reason='transport-failed'; break }
    $obj = $raw | ConvertFrom-Json
    $rows = Count-Edges $obj
    if(-not $needData){ break }
    if($rows -gt 0){ break }
    if($verdict -and $verdict.ToUpperInvariant() -eq 'REJECTED'){ break }
    # "Resolved but empty" is believed only after a further quiet window produces no NEW verdict.
    # Otherwise the frame we acted on may have belonged to the PREVIOUS widget, and this one's own
    # compute is still running - observed live, marking widgets with data as empty.
    if($verdict -and $confirms -ge $maxConfirms){ break }
    $left = $budgetMs - [int]$sw.ElapsedMilliseconds
    if($left -le 0){ break }
    $slice = [int][math]::Min([double]$plan.pollEveryMs,[double]$left)
    $wv = Wait-WidgetVerdict $slice $plan
    $st.waitedMs = $st.waitedMs + [int]$wv.waitedMs
    if($wv.verdict){ $verdict = [string]$wv.verdict; $st.lastVerdict = $verdict }
    elseif($verdict){ $confirms = $confirms + 1 }   # quiet confirm window: nothing new arrived
    if($verdict -and $verdict.ToUpperInvariant() -eq 'REJECTED'){ break }   # never coming; do not re-query
  }
  $sw.Stop()

  if(-not $needData){ $st.outcome='filled'; $st.reason=$null }
  elseif($failed){ $st.outcome='incomplete' }
  else {
    $st.outcome = Get-WidgetOutcome $verdict $rows ($budgetMs - [int]$sw.ElapsedMilliseconds) $script:outstandingComputes
    if($st.outcome -eq 'incomplete' -and -not $st.reason){
      if($verdict -and $script:outstandingComputes -gt 0){ $st.reason='stale-verdict-risk' }
      else { $st.reason='budget-exhausted' }
    }
  }

  # Pagination. A faulted page is NOT a last page: breaking out as if it were would emit 500 of 2000
  # rows as a complete widget, which the closer would certify and the analyzer would total.
  if($needData -and $st.outcome -eq 'filled' -and $obj -and $obj.data.widget -and $rows -gt 0){
    $wd=$obj.data.widget.data
    $all=[System.Collections.ArrayList]@(); $wd.edges | ForEach-Object {[void]$all.Add($_)}
    $pi=$wd.pageInfo; $st.pagesFetched=1; $truncated=$false
    while($pi.hasNextPage){
      $praw = Invoke-GQL $q @{sid=$script:socketId;dr=$dr;cp=$cp;after=$pi.endCursor}
      $st.queries = $st.queries + 1
      if(Test-FetchFailed $praw){ $truncated=$true; break }
      $pg=$null; try { $pg=($praw|ConvertFrom-Json).data.widget.data } catch { $pg=$null }
      if(-not $pg){ $truncated=$true; break }
      $pgEdges = $pg.edges
      if($null -eq $pgEdges -or @($pgEdges).Count -eq 0){ $pi=$pg.pageInfo; break }
      $pg.edges | ForEach-Object {[void]$all.Add($_)}
      $pi=$pg.pageInfo; $st.pagesFetched = $st.pagesFetched + 1
    }
    # ANLZ-aUniformLattice-2 D6: record what the loop OBSERVED, not only what it concluded. `truncated`
    # and the final `hasNextPage` had no carrier before, so widget.pageInfo had to be reconstructed from
    # `reason` -- which cannot distinguish "drained cleanly" from "never paginated".
    $st.truncated=[bool]$truncated; $st.hasNextPage=[bool]$pi.hasNextPage
    if($truncated -or $pi.hasNextPage){
      $st.outcome='incomplete'; $st.reason='partial-pages'; $st.endCursor=[string]$pi.endCursor
    }
    $obj.data.widget.data.edges=$all.ToArray(); $obj.data.widget.data.pageInfo=$pi
  }

  # A widget that ended with NO verdict may still have a compute running server-side. Reconnecting
  # mints a new socketId, which orphans it, so it can never be mis-read as the next widget's answer.
  if($st.outcome -eq 'incomplete'){
    $script:outstandingComputes = $script:outstandingComputes + 1
    [void](Reset-Socket)
  }
  $script:lastFetchOutcome = $st
  return $obj
}
function New-RelDateRange($count,$measure){
  return [pscustomobject]@{ parent=$null; primary=[pscustomobject]@{ count=$count; measure=$measure; type='RELATIVE' }; comparison=$null; baseDate=$null; timeZone=$null }
}

# ===================== field probe (ANLZ-aUniformLattice-2 S14/D9) =====================
# GraphQL introspection is disabled on this endpoint, so the only way to learn whether a field exists
# is to name it and read the error. Each candidate declares EXACTLY the variables its selection uses:
# GraphQL's "all variables used" rule rejects a document that declares an unused one, so a single
# template would fail every probe for the wrong reason.
function Get-FieldProbeCandidates(){
  return @(
    [ordered]@{ field='metrics[].aggregation';   leaf='aggregation';       vars='none';      sel='metrics:fields(type:METRIC){edges{node{aggregation}}}' }
    [ordered]@{ field='widget.dateRange';        leaf='dateRange';         vars='none';      sel='dateRange' }
    [ordered]@{ field='widget.filters';          leaf='filters';           vars='none';      sel='filters' }
    [ordered]@{ field='widget.segments';         leaf='segments';          vars='none';      sel='segments' }
    [ordered]@{ field='dims[].isPartition';      leaf='isPartition';       vars='none';      sel='dims:fields(type:DIMENSION){edges{node{isPartition}}}' }
    [ordered]@{ field='widget.serverRowTotal';   leaf='serverRowTotal';    vars='none';      sel='serverRowTotal' }
    [ordered]@{ field='data.totalCount';         leaf='totalCount';        vars='sid-dr-cp'; sel='data(first:1,socketId:$sid,referenceDateRange:$dr,referenceCompareDate:$cp){totalCount}' }
  )
}
# Trim a backend string to something safe to persist: the extraction document has no scrubber of its
# own, and the probe records a server message verbatim.
function Limit-ProbeDetail($text){
  $t = [string]$text
  if(-not $t){ return $null }
  $t = $t -replace '(?i)swy\.do/shares/[A-Za-z0-9_-]+','[redacted-share-link]'
  $t = $t -replace '(?i)/g/[A-Za-z0-9_-]+/reports/','/g/[redacted]/reports/'
  $t = $t -replace '\s+',' '
  if($t.Length -gt 300){ $t = $t.Substring(0,300) }
  return $t
}
# The probe issues its OWN request rather than going through Invoke-GQL, because Invoke-GQL surfaces no
# status code, and a validation failure is the ANSWER here while Invoke-GQL treats it as fatal.
# Verified live 2026-08-05: every absent field answers 400 with GRAPHQL_VALIDATION_FAILED, every
# present field answers 200. Get-FieldProbeVerdict needs the BODY to call a field absent (the code
# plus the leaf name); status alone yields 'unknown'. The body comes from Get-HttpErrorBody
# (EXTR-aStrictSchema-1); the stream-only read it replaced came back empty under PS 5.1, which
# left every absent field 'unknown'.
function Invoke-ProbeRequest($q,$vars){
  $payload = @{query=$q; variables=$vars} | ConvertTo-Json -Compress -Depth 40
  $out=[ordered]@{ status=0; body='' }
  try {
    $r = Invoke-WebRequest "https://graphql.swydo.com" -Method Post -UseBasicParsing -TimeoutSec $script:httpTimeoutSec `
           -Headers @{authorization="Bearer $script:jwt"; "content-type"="application/json"} -Body $payload
    $out.status=[int]$r.StatusCode; $out.body=[string]$r.Content
  } catch {
    $errRec=$_
    $resp=$null; try { $resp=$errRec.Exception.Response } catch {}
    if($resp){
      try { $out.status=[int]$resp.StatusCode } catch { $out.status=-1 }
      $out.body = Get-HttpErrorBody $errRec $resp
    } else { $out.status=-1; $out.body=[string]$errRec.Exception.Message }
  }
  return $out
}
# Three-state, positive-evidence classification. Inferring "field exists" from the absence of a match
# would record present=$true for every 401, 5xx and rate limit, so both verdicts need their own evidence
# and everything else stays unknown -- the discipline Probe-WidgetMonths applies to an unsettled probe.
function Get-FieldProbeVerdict($status,$body,$leaf){
  $out=[ordered]@{ present='unknown'; detail=$null }
  $st=0; try { $st=[int]$status } catch { $st=0 }
  $o=$null
  try { $o = $body | ConvertFrom-Json } catch { $o=$null }
  $errs=@(); if($o){ try { if($o.errors){ $errs=@($o.errors) } } catch { $errs=@() } }
  if($errs.Count -gt 0){
    $msgs=@($errs | ForEach-Object { [string]$_.message })
    $out.detail=(Limit-ProbeDetail ($msgs -join ' | '))
    $validation=$false
    foreach($e in $errs){ try { if([string]$e.extensions.code -eq 'GRAPHQL_VALIDATION_FAILED'){ $validation=$true } } catch {} }
    $names=$false
    foreach($m in $msgs){ if($m -and $m -match [regex]::Escape([string]$leaf)){ $names=$true; break } }
    # Both signals required: a validation failure that names some OTHER field is not evidence about this one.
    if($validation -and $names){ $out.present=$false }
    return $out
  }
  if($st -eq 200){
    $hasData=$false; try { $hasData = ($null -ne $o -and $null -ne $o.data) } catch { $hasData=$false }
    if($hasData){ $out.present=$true; return $out }
  }
  $out.detail=(Limit-ProbeDetail ('http ' + $st + ' ' + $body))
  return $out
}
# `node` is a LEAF in $script:baseQ (data(...){edges{node}} has no sub-selection), so a row-level field
# can never be probed by GraphQL here -- the error would name `node`, not the candidate. Enumerate the
# deserialized blob's own keys instead. Pure.
function Get-BlobKeyProbe($obj){
  $node=$null
  try {
    $edges=@($obj.data.widget.data.edges)
    foreach($e in $edges){ if($e -and $e.node){ if($e.node.isTotals){ $node=$e.node; break } } }
    if($null -eq $node -and $edges.Count -gt 0){ $node=$edges[0].node }
  } catch { $node=$null }
  if($null -eq $node){ return $null }
  $keys=@(); try { $keys=@($node.PSObject.Properties.Name | Sort-Object) } catch { $keys=@() }
  return [ordered]@{ field='rows[].isTotalOfShownRows'; kind='blob-keys'
                     present=$(if($keys -contains 'isTotalOfShownRows'){$true}else{$false}); observedKeys=@($keys) }
}
# Runs only under -ProbeFields. Each candidate is wrapped individually so one failure cannot void the
# whole probe, and no candidate is retried.
function Invoke-FieldProbe($widgetId,$dr,$cp){
  $out=@()
  foreach($c in @(Get-FieldProbeCandidates)){
    $decl=''; $vars=@{}
    if($c.vars -eq 'sid'){ $decl='($sid:ID!)'; $vars=@{sid=$script:socketId} }
    elseif($c.vars -eq 'sid-dr-cp'){ $decl='($sid:ID!,$dr:DateRange!,$cp:ComparePeriod!)'; $vars=@{sid=$script:socketId;dr=$dr;cp=$cp} }
    $q = 'query' + $decl + '{widget(id:"' + $widgetId + '"){' + $c.sel + '}}'
    $r=$null
    try { $r = Invoke-ProbeRequest $q $vars } catch { $r=[ordered]@{ status=-1; body=[string]$_.Exception.Message } }
    $v = Get-FieldProbeVerdict $r.status $r.body $c.leaf
    $out += ,([ordered]@{ field=[string]$c.field; kind='gql'; present=$v.present; detail=$v.detail })
  }
  return ,@($out)
}

# --- normalize one widget into schema v3 ---
function Normalize-Widget($wmeta,$obj,$outcome,$index){
  $w = $obj.data.widget
  $kind = if($wmeta.visual -eq 'TEXT'){'text'}
          elseif($wmeta.visual -eq 'PAGE_BREAK'){'pageBreak'}
          elseif($w.source){'data'}
          elseif($w.manualKpiOptions){'manualKpi'}
          else{'unknown'}
  # S4: dataSourceId/partId are already fetched at the source.parts selection and were dropped here.
  $providers=@(); if($w.source -and $w.source.parts){ $providers=@($w.source.parts | ForEach-Object { [ordered]@{ id=$_.provider.id; name=$_.provider.name; partId=$_.id; dataSourceId=$(if($_.dataSource){$_.dataSource.id}else{$null}) } }) }
  $out = [ordered]@{
    id=$wmeta.id; visual=$wmeta.visual; kind=$kind
    section=$script:secMap[$wmeta.section]; title=$w.displayOptions.title
    provider=$(if($providers.Count -gt 0){$providers[0].name}else{$null}); providers=$providers
  }
  # S6/D2: defensive -- Test-Extractor seeds $script:secMap by hand, so an unseeded parallel map must
  # not throw under $ErrorActionPreference='Stop'.
  $out.sectionHidden = [bool]$(if($script:secHidden){ $script:secHidden[$wmeta.section] } else { $false })
  # S10/D1: 0 is a valid ordinal, so this is a null test and never a truthiness test.
  if($null -ne $index){ $out.documentIndex = [int]$index }
  # S7: template identity, for detecting the same widget cloned across sections.
  if($w.widgetTemplate){ $out.widgetTemplateId=$w.widgetTemplate.id; $out.widgetTemplateLinked=[bool]$w.widgetTemplate.linked }
  # S15: the per-widget date range. The field probe proved this EXISTS (verified live 2026-08-05), which
  # settles the residual U6:243 / U7 R17 / U9 FP-1 all cite as undetectable-from-schema-v2. `inherited`
  # is the common case: primary.type=='PARENT' means the widget uses the report's own range, so any other
  # value is a genuine per-widget override and a cell built from that widget is NOT period-homogeneous.
  if($w -and $w.PSObject -and $w.PSObject.Properties['dateRange']){
    $wdr=$w.dateRange
    $ptype=$null; try { if($wdr -and $wdr.primary){ $ptype=[string]$wdr.primary.type } } catch { $ptype=$null }
    $out.dateRangeRef=$wdr
    $out.dateRangeInherited=[bool]($ptype -eq 'PARENT')
  }
  # S5/D6: completeness is keyed off FETCH INTENT, not the normalized kind -- a data widget whose fetch
  # returned $null degrades to kind='unknown', and that is exactly the widget whose completeness matters.
  if(($wmeta.visual -ne 'TEXT') -and ($wmeta.visual -ne 'PAGE_BREAK') -and ($null -ne $outcome)){
    $oc=[string]$outcome.outcome
    $out.fetchOutcome=$oc
    $out.fetchReason=$(if($outcome.reason){[string]$outcome.reason}else{$null})
    $out.pagesComplete=[bool](($oc -eq 'filled' -or $oc -eq 'empty-resolved') -and ([string]$outcome.reason -ne 'partial-pages'))
    $out.pageInfo=[ordered]@{ pagesFetched=[int]$outcome.pagesFetched; endCursor=$(if($outcome.endCursor){[string]$outcome.endCursor}else{$null})
                              truncated=[bool]$outcome.truncated; hasNextPage=[bool]$outcome.hasNextPage }
  }
  if($w.manualKpiOptions){ $out.manualKpi=[ordered]@{ value=$w.manualKpiOptions.value; compareValue=$w.manualKpiOptions.compareValue } }
  if($kind -eq 'text'){ $out.text=(Flatten-Text $w.content).Trim() }
  elseif($kind -eq 'data'){
    $out.comparisonFormat=$w.comparisonFormat
    $cc=$null; foreach($e in $w.data.edges){ if($e.node.meta -and $e.node.meta.currencyCode){ $cc=$e.node.meta.currencyCode; break } }
    if($cc){ $out.currencyCode=$cc }
    if($w.target -and $null -ne $w.target.value){ $out.target=[ordered]@{ value=$w.target.value } }
    $dims=@(); if($w.dims -and $w.dims.edges){ $dims=@($w.dims.edges|ForEach-Object{ [ordered]@{name=$_.node.name; id=$_.node.id} }) }
    $mets=@(); if($w.metrics -and $w.metrics.edges){ $mets=@($w.metrics.edges|ForEach-Object{ $_.node }) }
    # S1: dimensions[] stays the STRING array, byte-for-byte. Re-keying it to objects would break the
    # anchored day/week/month guard in Get-TimeSeries, the DISC_CROSS_WIDGET dimension signature and the
    # headline's table-total scope string -- none of which the suites would catch.
    $out.dimensions=@($dims|ForEach-Object{ $_.name })
    $out.dimensionRefs=@($dims|ForEach-Object{ [ordered]@{ name=$_.name; id=$_.id } })
    # S2/S3: cellKey is the key the UNTOUCHED row loop below actually writes; providerId is the prefix
    # three analyzer passes re-derive today.
    $mKeys=Get-UniqKeySeq $mets   # already array-wrapped by the callee; re-wrapping would NEST it
    $out.metrics=@(for($mi=0;$mi -lt @($mets).Count;$mi++){
      $src=@($mets)[$mi]
      $m=[ordered]@{name=$src.name; id=$src.id}
      $u=Unit-Of $src.id; if($u){$m.unit=$u}
      $m.cellKey=$mKeys[$mi]
      $m.providerId=(($src.id -split ':')[0])
      $m
    })
    $nd=$dims.Count
    $rows=[System.Collections.ArrayList]@()
    $rowOrd=0
    foreach($e in $w.data.edges){
      $node=$e.node
      $rk=if($node.isTotals){'total'}elseif($node.isSubtotals){'subtotal'}else{'data'}
      $dmap=[ordered]@{}
      for($i=0;$i -lt $nd;$i++){ $k=Uniq-Key $dmap $dims[$i].name $dims[$i].id $i; $dmap[$k]=(DimName $node.cells[$i]) }
      $mmap=[ordered]@{}
      for($j=0;$j -lt $mets.Count;$j++){ $k=Uniq-Key $mmap $mets[$j].name $mets[$j].id $j; $cur=$node.cells[$nd+$j]; $cmp=if($node.compareCells){$node.compareCells[$nd+$j]}else{$null}; $mmap[$k]=[ordered]@{current=$cur;compare=$cmp} }
      # S11: rowKey is APPENDED; kind/dimensions/metrics keep their construction and their order.
      [void]$rows.Add([ordered]@{ kind=$rk; dimensions=$dmap; metrics=$mmap; rowKey=(Get-RowKey $rowOrd @($dmap.Values)) })
      $rowOrd=$rowOrd+1
    }
    $out.rows=$rows
    # S8: what an aggregation may legally take from this widget, declared instead of re-derived.
    $kc=[ordered]@{ data=0; subtotal=0; total=0 }
    foreach($r in $rows){ $kk=[string]$r.kind; if($kc.Contains($kk)){ $kc[$kk]=[int]$kc[$kk]+1 } }
    $out.hasTotalRow=[bool]([int]$kc['total'] -gt 0)
    $out.rowKindCounts=$kc
    # S9/D7: the first-wins $cc loop above is untouched. This is a SEPARATE encounter-order pass, with a
    # -notcontains dedupe rather than Sort-Object -Unique, so the array cannot reorder into something
    # that looks like a different first-wins answer.
    $ccAll=@()
    foreach($e in $w.data.edges){ if($e.node.meta -and $e.node.meta.currencyCode){ $c1=[string]$e.node.meta.currencyCode; if($ccAll -notcontains $c1){ $ccAll += $c1 } } }
    $out.currencyCodes=@($ccAll)
    $out.currencyBasis=$(if(@($ccAll).Count -gt 0){'row-meta'}else{'absent'})
  }
  $out.raw = $w    # null-safe: $w may be null on an error response
  return $out
}

# ===================== provider filter (--platform) pure helpers =====================
# Normalize a -Platform value (repeated and/or comma-lists) to a lowercased provider-id set.
function Parse-PlatformFilter($platform){
  $out=@(); foreach($x in @($platform)){ foreach($t in ([string]$x -split ',')){ $t=$t.Trim().ToLower(); if($t){ $out += $t } } }
  # ANLZ-aUniformLattice-7: the unary comma is load-bearing. `return @()` collapses to $null at the call
  # site, ConvertTo-Json then renders that $null as `{}` rather than `[]`, ConvertFrom-Json turns it back
  # into an empty PSCustomObject, and a truthiness test counts that object as ONE filter entry -- which
  # made every UNFILTERED report emit a false, force-surfaced PROVIDER_FILTERED major claiming the report
  # excluded every platform. Verified live 2026-08-05.
  return ,@(@($out) | Sort-Object -Unique)
}
# Keep-if-ANY: a widget is kept when any of its provider ids is wanted (whole widget; never split a blended widget).
function Test-ProviderMatch($widgetProviderIds,$wanted){
  if(@($wanted).Count -eq 0){ return $true }   # no filter => keep everything
  foreach($p in @($widgetProviderIds)){ if(([string]$p).ToLower() -in $wanted){ return $true } }
  return $false
}

# ===================== trend (opt-in wide monthly pull) pure helpers =====================
# The ladder is a COARSE bracket, bisected to the true ceiling so months between rungs are not lost (C1).
$script:TrendLadder = @(48,36,24,18,12)   # months, descending

# Own month-dimension detector for the trend path (decoupled from Analyze's two detectors, per review).
function Test-TrendTimeWidget($dimNames){
  foreach($d in @($dimNames)){ if([string]$d -match '(?i)(^|[^a-z])(month|week|date|day)([^a-z]|$)'){ return $true } }
  return $false
}
# Normalize a dimension label to a YYYY-MM key, or $null if it is not a month bucket (real-row gate).
function ConvertTo-MonthKey($label){
  $s=[string]$label
  if($s -match '^(\d{4})-(\d{2})$'){ return $s }
  if($s -match '^(\d{4})-(\d{2})-\d{2}$'){ return ($Matches[1]+'-'+$Matches[2]) }
  if($s -match '^(\d{4})(\d{2})$'){ return ($Matches[1]+'-'+$Matches[2]) }
  return $null
}
# Month arithmetic on YYYY-MM as an ordinal (year*12 + monthIndex) so comparisons/diffs are exact.
function MonthKeyToOrdinal($mk){ if([string]$mk -match '^(\d{4})-(\d{2})$'){ return ([int]$Matches[1])*12 + ([int]$Matches[2] - 1) } return $null }
function OrdinalToMonthKey($o){ $y=[math]::Floor($o/12); $m=($o % 12)+1; return ('{0:D4}-{1:D2}' -f [int]$y,[int]$m) }
# The most-recent $minRun month keys must be strictly consecutive (rejects sparse/gapped false ceilings, M3).
function Test-TrailingContiguous($monthKeys,$minRun){
  $ords=@($monthKeys | ForEach-Object { MonthKeyToOrdinal $_ } | Where-Object { $null -ne $_ } | Sort-Object -Descending)
  if($ords.Count -lt $minRun){ return $false }
  for($i=0;$i -lt ($minRun-1);$i++){ if(($ords[$i]-$ords[$i+1]) -ne 1){ return $false } }
  return $true
}
# Choose the bracket: R = widest ladder rung with >=2 real months, F = narrowest empty rung above R.
# $probeMap: N(int) -> realRowCount. Returns @{ R=<int|null>; F=<int|null> }. Assumes monotonic (rows for
# N<=ceiling, empty above) which matches the observed overshoot-empties.
function Select-CeilingBracket($probeMap){
  $R=$null; $F=$null
  foreach($n in $script:TrendLadder){          # descending 48..12
    if(-not $probeMap.Contains($n)){ continue }
    if([int]$probeMap[$n] -ge 2){ $R=$n; break }   # first non-empty while descending = widest with rows
    else { $F=$n }                                 # narrowest empty seen above R
  }
  return @{ R=$R; F=$F }
}
# Next probe N strictly inside (R,F); $null once converged (F-R<=1) -> the true ceiling is R.
function Get-NextBisectN($R,$F){
  if($null -eq $R -or $null -eq $F){ return $null }
  if(($F - $R) -le 1){ return $null }
  return [int][math]::Floor(($R + $F)/2)
}
# TTL freshness for the ceiling cache (pure; injected $now).
function Test-CeilingFresh($discoveredAt,$now,$ttlDays){
  if(-not $discoveredAt){ return $false }
  try { $d=[datetimeoffset]::Parse([string]$discoveredAt).UtcDateTime } catch { return $false }
  return ((([datetimeoffset]$now).UtcDateTime - $d).TotalDays -lt $ttlDays)
}
# Current calendar month (the partial month to drop), from $now.
function Get-CurrentMonthKey($now){ return ([datetimeoffset]$now).ToString('yyyy-MM') }
# Extract per-month raw cells from a fetched single-time-dimension widget object.
# Returns @{ windowStatus = ok|overshoot-empty|error; metricIds[]; months[ @{ month; currency; values{metricId->raw} } ] }.
function Get-TrendMonthCells($obj,$outcome){
  $out=[ordered]@{ windowStatus='ok'; metricIds=@(); months=@() }
  $w=$null; try { $w=$obj.data.widget } catch {}
  if(-not $w){
    # An unanswered window is NOT an overshoot. Recording it as one is how a slow response became a
    # false history ceiling and silently truncated a client's trend.
    if($outcome -and [string]$outcome.outcome -eq 'incomplete'){ $out.windowStatus='unsettled'; return $out }
    $out.windowStatus='error'; return $out
  }
  $mets=@(); if($w.metrics -and $w.metrics.edges){ $mets=@($w.metrics.edges | ForEach-Object { $_.node }) }
  $dims=@(); if($w.dims -and $w.dims.edges){ $dims=@($w.dims.edges | ForEach-Object { $_.node }) }
  $out.metricIds=@($mets | ForEach-Object { [string]$_.id })
  $nd=$dims.Count
  $edges=@(); if($w.data -and $w.data.edges){ $edges=@($w.data.edges) }
  if($edges.Count -eq 0){
    if($outcome -and [string]$outcome.outcome -eq 'incomplete'){ $out.windowStatus='unsettled'; return $out }
    $out.windowStatus='overshoot-empty'; return $out
  }
  # Resolve currency WIDGET-WIDE (like Normalize-Widget): low/zero-activity months can omit meta.currencyCode,
  # and a per-row currency would fork one real series into two basisVersions downstream (currency is in the hash).
  $wCur=$null; foreach($e in $edges){ if($e.node.meta -and $e.node.meta.currencyCode){ $wCur=[string]$e.node.meta.currencyCode; break } }
  $months=[System.Collections.ArrayList]@()
  foreach($e in $edges){
    $node=$e.node
    if($node.isTotals -or $node.isSubtotals){ continue }        # exclude total/subtotal rows
    if($nd -lt 1){ continue }
    $mk=ConvertTo-MonthKey $node.cells[0]
    if(-not $mk){ continue }                                    # not a month bucket -> skip
    $vals=[ordered]@{}
    for($j=0;$j -lt $mets.Count;$j++){ $vals[[string]$mets[$j].id]=$node.cells[$nd+$j] }
    [void]$months.Add([ordered]@{ month=$mk; currency=$wCur; values=$vals })
  }
  $out.months=@($months)
  return $out
}
# --- impure probe orchestration (hits the network; the pure bracket/bisect it calls are unit-tested) ---
# Four-state probe result. 'rejected' is Swydo explicitly refusing the window (measured 44-260 ms) and
# is the ONLY definitive overshoot signal; 'unsettled' means no answer at all and must never be read
# as one.
function Probe-WidgetMonths($w,$n){
  $popt = $script:probeOpt
  if($null -eq $popt){ $popt = $script:fetchOpt }
  $o = Fetch-Widget $w (New-RelDateRange (-1*$n) 'month') $null $popt
  $rec = $script:lastFetchOutcome
  $months = @()
  if($o){ $months = @((Get-TrendMonthCells $o $rec).months | ForEach-Object { $_.month }) }
  $state = 'unsettled'
  if(@($months).Count -gt 0){ $state = 'has-months' }
  elseif($rec -and [string]$rec.outcome -eq 'rejected'){ $state = 'rejected' }
  elseif($rec -and [string]$rec.outcome -eq 'empty-resolved'){ $state = 'empty-resolved' }
  return [ordered]@{ state=$state; months=@($months) }
}
# Retry an unsettled window ONCE before believing it: the silent band is transient. Measured on the
# QCU Facebook widget, a 37-month window stayed silent for 30 s and then returned REJECTED in 49 ms
# on the very next attempt. A window still unsettled after the retry is treated as overshoot - the
# conservative direction, since claiming history you cannot prove is the worse error - and marks the
# resulting ceiling as a lower bound rather than a measurement.
function Get-CeilingProbe($w,$n){
  $r = Probe-WidgetMonths $w $n
  $unc = $false
  if([string]$r.state -eq 'unsettled'){
    $plan = $script:fetchPlan
    if($null -eq $plan){ $plan = Get-FetchPlan $null }
    if($plan.retryUnsettledOnce){ $r = Probe-WidgetMonths $w $n }
    if([string]$r.state -eq 'unsettled'){ $unc = $true }
  }
  return @{ result=$r; uncertain=$unc }
}
# Per-widget ceiling: lazily probe the ladder descending (stop at first rung with >=2 trailing-contiguous
# months = R, prior empty = F), then bisect (R,F) to the true max N. Returns months (0 = no monthly history).
# Sets $script:lastCeilingUncertain when any rung stayed unanswered, so coverage can say so.
function Get-WidgetCeiling($w){
  $R=$null; $F=$null; $unc=$false
  foreach($n in $script:TrendLadder){
    $pr = Get-CeilingProbe $w $n
    if($pr.uncertain){ $unc=$true }
    if(Test-CeilingStillValid $pr.result 2){ $R=$n; break } else { $F=$n }
  }
  if($null -eq $R){ $script:lastCeilingUncertain=$unc; return 0 }
  while($true){
    $mid = Get-NextBisectN $R $F
    if($null -eq $mid){ break }
    $pr = Get-CeilingProbe $w $mid
    if($pr.uncertain){ $unc=$true }
    if(Test-CeilingStillValid $pr.result 2){ $R=$mid } else { $F=$mid }
  }
  $script:lastCeilingUncertain=$unc
  return $R
}

# U8: resolve the report's RELATIVE date range to a concrete calendar span at extraction time.
# Accepted domain (live-verified family ONLY): type RELATIVE, count -1, measure month|quarter|year
# => the single complete calendar <measure> immediately BEFORE the anchor's current one (the
# Derive-Periods rule, verified live on the QCU quarter report). Anything else => primary=$null
# plus a note: an honest non-answer, never a guessed span (a wrong span could later feed U7b's
# only major). Pure; $anchor is a [datetime]; date-only arithmetic; InvariantCulture formatting.
# count cast is [double] NOT [int]: PS 5.1 [int] banker's-rounds -0.6/-1.4 to -1, which would
# resolve a fractional hand-edited count to a complete span (violates D1). [double] keeps -1 exact.
# EXTR-aUniformLattice-1 (D3): the window immediately preceding a primary, same length. Pure date
# arithmetic on .Date values, InvariantCulture on every boundary -- PS 5.1 parsing and formatting are
# culture-sensitive, so a de-DE host must produce byte-identical strings.
function Get-PreviousWindow($start,$end){
  $inv=[Globalization.CultureInfo]::InvariantCulture
  $s=$null; $e=$null
  try { $s=[datetime]::ParseExact([string]$start,'yyyy-MM-dd',$inv).Date } catch { return $null }
  try { $e=[datetime]::ParseExact([string]$end,'yyyy-MM-dd',$inv).Date } catch { return $null }
  if($e -lt $s){ return $null }
  $len = ($e - $s).Days + 1
  $prevEnd = $s.AddDays(-1)
  $prevStart = $prevEnd.AddDays(-1*($len-1))
  return [ordered]@{ start=$prevStart.ToString('yyyy-MM-dd',$inv); end=$prevEnd.ToString('yyyy-MM-dd',$inv); lengthDays=$len }
}
# The full calendar month before the month that starts on $start (e.g. 2026-11-01 -> 2026-10-01..2026-10-31).
# A one-calendar-month report compares against THIS, not a same-length window (2026-10-02..2026-10-31):
# clients read "vs October" as the whole of October. Pure; $null when $start is not a 1st.
function Get-PreviousCalendarMonth($start){
  $inv=[Globalization.CultureInfo]::InvariantCulture
  $s=$null
  try { $s=[datetime]::ParseExact([string]$start,'yyyy-MM-dd',$inv).Date } catch { return $null }
  if($s.Day -ne 1){ return $null }
  $ps=$s.AddMonths(-1); $pe=$s.AddDays(-1)
  return [ordered]@{ start=$ps.ToString('yyyy-MM-dd',$inv); end=$pe.ToString('yyyy-MM-dd',$inv); lengthDays=(($pe-$ps).Days+1) }
}
# Swydo's compare spec for the previous calendar month. Live-probed 2026-12-07 on the QCU report:
# Nov primary + PERIOD/PREVIOUS_MONTH returned 20417 Google impressions = a STATIC 2026-10-01..31 pull,
# while FROM 2026-10-01 returned 20270 (= 10-01..10-30: FROM is same-length-from-date). Still proven
# per run before trust (see the D6b probe below).
function New-ComparePeriodPreviousMonth { return [pscustomobject]@{ parentComparePeriod=$null; comparePeriod=[pscustomobject]@{ type='PERIOD'; period='PREVIOUS_MONTH' } } }
# The month-path gate. Only a primary that is exactly ONE full calendar month, under a compare we
# already computed, may switch to the previous calendar month. Quarters, partial months and
# multi-month windows keep the same-length window. Pure; returns the month window or $null.
function Get-MonthCompareWindow($rp,$compareBasis){
  if([string]$compareBasis -ne 'computed' -or $null -eq $rp){ return $null }
  if(-not $rp.calendarAligned){ return $null }
  if(-not $rp.startYm -or ([string]$rp.startYm -ne [string]$rp.endYm)){ return $null }
  return (Get-PreviousCalendarMonth $rp.startDate)
}
# Switch the run state onto the (still unproven) previous-calendar-month compare. The same-length
# window stays in $script:sameLengthCp / $script:sameLengthPrev so every failure path can return to it.
function Enter-MonthComparePath($pm){
  $script:monthCompare   = $true
  $script:sameLengthPrev = $script:periodResolved.previous
  $script:reportCp       = New-ComparePeriodPreviousMonth
  $script:periodResolved.previous = [ordered]@{ start=[string]$pm.start; end=[string]$pm.end }
  $script:periodResolved.previousLengthDays = [int]$pm.lengthDays
  $script:periodResolved.basis = 'previous-calendar-month'
}
# Undo Enter-MonthComparePath: back to the same-length window. Idempotent, and safe when the month path
# never ran (then it only re-asserts the same-length state). Called on EVERY path that does not end
# with a proven month compare: the D6b fallback, D6 flipping to 'untrusted', and the pre-fetch check.
function Restore-SameLengthCompare {
  $script:monthCompare = $false
  $script:reportCp     = $script:sameLengthCp
  if($null -ne $script:periodResolved){
    if($null -ne $script:sameLengthPrev){ $script:periodResolved.previous = $script:sameLengthPrev }
    $script:periodResolved.basis = 'previous-period'
    # Same-length path: previousLengthDays == lengthDays (see the periodResolved comment in the run body).
    $script:periodResolved.previousLengthDays = [int]$script:periodResolved.lengthDays
  }
}
# The one way the run marks the compare untrusted, so the month state can never survive it.
function Set-CompareBasisUntrusted {
  $script:compareBasis = 'untrusted'
  $script:monthCompareFallback = $null   # 'untrusted' has its own disclosure; a fallback note would be a second one
  Restore-SameLengthCompare
}
# Probe fetches share the run's reconnect limit, the outstanding-compute guard and the last-outcome
# slot with the main fetch. Snapshot them before the probes and put them back after, so a probe can
# never starve or mislabel the report fetch. (Probe WAIT time is deliberately NOT given back: it was
# really spent, so it stays in $script:totalWaitedMs and meta.fetchBudget.totalWaitedMs says so.)
function Get-ProbeFetchSnapshot {
  return @{ reconnects=[int]$script:reconnects; outstandingComputes=[int]$script:outstandingComputes; lastFetchOutcome=$script:lastFetchOutcome }
}
function Restore-ProbeFetchState($snap){
  if($null -eq $snap){ return }
  $script:reconnects       = [int]$snap.reconnects
  $script:lastFetchOutcome = $snap.lastFetchOutcome
  if([int]$script:outstandingComputes -gt [int]$snap.outstandingComputes){
    # A probe left a compute running on the LIVE socket (its own reconnect failed). Zeroing the count
    # would let that late verdict be read as the first report widget's answer, so orphan it with a
    # fresh socket instead. Connect-Ws is used directly so the main fetch keeps its full reconnect
    # allowance; if it fails, socketId is null and the first report widget reconnects itself.
    if(Connect-Ws){ $script:outstandingComputes = [int]$snap.outstandingComputes }
  } else {
    $script:outstandingComputes = [int]$snap.outstandingComputes
  }
}
function Test-ProbeNumeric($c){
  if($null -eq $c -or $c -is [bool]){ return $false }
  return ($c -is [double] -or $c -is [int] -or $c -is [long] -or $c -is [decimal] -or $c -is [single])
}
# Integers compare exactly; anything else within 1e-9 relative (floor 1e-6 absolute for tiny values),
# so a float that round-trips through JSON differently is not read as a different window.
function Test-ProbeNumberEqual($a,$b){
  if(-not (Test-ProbeNumeric $a) -or -not (Test-ProbeNumeric $b)){ return $false }
  $x=[double]$a; $y=[double]$b
  if(($x -eq [math]::Floor($x)) -and ($y -eq [math]::Floor($y))){ return ($x -eq $y) }
  $tol=[math]::Max(1e-9 * [math]::Max([math]::Abs($x),[math]::Abs($y)), 1e-6)
  return ([math]::Abs($x - $y) -le $tol)
}
# The only rows that can witness a WINDOW: a totals row, or the single row of a widget with no
# dimensions (a KPI). A first-edge fallback can be one day of a by-day table, whose value says nothing
# about which window was summed. Pure; $null when the widget has no admissible row.
function Get-ProbeWitnessNode($obj){
  if($null -eq $obj){ return $null }
  $edges=@()
  try { $edges=@($obj.data.widget.data.edges | Where-Object { $null -ne $_ }) } catch { return $null }
  if($edges.Count -eq 0){ return $null }
  foreach($e in $edges){ if($e.node -and $e.node.isTotals){ return $e.node } }
  if($edges.Count -ne 1 -or $null -eq $edges[0].node){ return $null }
  $nDims=0; try { if($obj.data.widget.dims -and $obj.data.widget.dims.edges){ $nDims=@($obj.data.widget.dims.edges).Count } } catch { $nDims=0 }
  if($nDims -gt 0){ return $null }
  return $edges[0].node
}
# Compare one widget's three witnesses cell-by-cell at the SAME index:
#   M = PREVIOUS_MONTH compare value, S = same-length compare value, P = STATIC previous-month current value.
# An index where M differs from P is a mismatch (PREVIOUS_MONTH did not return that month). An index
# where M equals P and differs from S proves it. M == S == P tells the windows apart on nothing.
# Verdict: 'mismatch' (any mismatching index wins), 'proven', 'non-discriminating', or 'misaligned'.
function Compare-MonthWitness($nM,$nS,$nP){
  $out=[ordered]@{ verdict='misaligned'; index=$null; month=$null; sameLength=$null; static=$null }
  if($null -eq $nM -or $null -eq $nS -or $null -eq $nP){ return $out }
  $m=@($nM.compareCells); $s=@($nS.compareCells); $p=@($nP.cells)
  if($null -eq $nM.compareCells -or $null -eq $nS.compareCells -or $null -eq $nP.cells){ return $out }
  if($m.Count -eq 0 -or $m.Count -ne $s.Count -or $m.Count -ne $p.Count){ return $out }
  $aligned=0; $proof=$null; $bad=$null
  for($i=0;$i -lt $m.Count;$i++){
    if(-not ((Test-ProbeNumeric $m[$i]) -and (Test-ProbeNumeric $s[$i]) -and (Test-ProbeNumeric $p[$i]))){ continue }
    $aligned++
    if(-not (Test-ProbeNumberEqual $m[$i] $p[$i])){ if($null -eq $bad){ $bad=$i } }
    elseif(-not (Test-ProbeNumberEqual $m[$i] $s[$i])){ if($null -eq $proof){ $proof=$i } }
  }
  if($aligned -eq 0){ return $out }
  $at=$null
  if($null -ne $bad){ $out.verdict='mismatch'; $at=$bad }
  elseif($null -ne $proof){ $out.verdict='proven'; $at=$proof }
  else { $out.verdict='non-discriminating'; return $out }
  $out.index=$at; $out.month=$m[$at]; $out.sameLength=$s[$at]; $out.static=$p[$at]
  return $out
}
# D6b, as a function so the suites can drive it with a fake fetch. $Fetch is called as
# (& $Fetch widget dateRange comparePeriod) and returns the GraphQL object (or $null).
#  - M and S use EXACTLY the production request shape: dateRange $null (inherits the report's own
#    range, e.g. the saved RELATIVE month/-1) with the month and same-length compares respectively.
#  - P is a STATIC pull of the previous month, with a VALID adjacent compare ($PrevStaticCp).
# Up to $MaxWidgets data widgets; stops at the first proving or mismatching witness; skips widgets
# whose shape cannot be compared. Skips (budget) when the run budget is under 2x the per-widget wait,
# so the probe can never eat the report fetch. Anything other than 'proven' means fall back.
function Invoke-MonthCompareProbe {
  param($Widgets,[scriptblock]$Fetch,$PrevStaticDr,$MonthCp,$SameLengthCp,$PrevStaticCp,
        [scriptblock]$BudgetLeftMs,[int]$PerWidgetWaitMs,[int]$MaxWidgets=5)
  $res=[ordered]@{ verdict='fallback'; reason='no-witness'; widgetId=$null; metricIndex=$null
                   monthValue=$null; sameLengthValue=$null; staticValue=$null; tried=0; skipped=@() }
  if($null -eq $Fetch -or $null -eq $MonthCp -or $null -eq $SameLengthCp -or $null -eq $PrevStaticCp -or $null -eq $PrevStaticDr){
    $res.reason='no-probe-shape'; return $res
  }
  $need = 2 * [double]$PerWidgetWaitMs
  foreach($w in @(@($Widgets | Where-Object { $null -ne $_ }) | Select-Object -First $MaxWidgets)){
    $left = [double]2147483647
    if($BudgetLeftMs){ $left = [double](& $BudgetLeftMs) }
    if($left -lt $need){ $res.reason='budget'; return $res }
    $res.tried = $res.tried + 1
    $nM = Get-ProbeWitnessNode (& $Fetch $w $null $MonthCp)
    if($null -eq $nM){ $res.skipped += ([string]$w.id + ':no-witness-row'); continue }
    $nS = Get-ProbeWitnessNode (& $Fetch $w $null $SameLengthCp)
    $nP = Get-ProbeWitnessNode (& $Fetch $w $PrevStaticDr $PrevStaticCp)
    $c = Compare-MonthWitness $nM $nS $nP
    if($c.verdict -eq 'proven' -or $c.verdict -eq 'mismatch'){
      $res.verdict = $(if($c.verdict -eq 'proven'){ 'proven' } else { 'fallback' })
      $res.reason = $c.verdict; $res.widgetId = $w.id; $res.metricIndex = $c.index
      $res.monthValue = $c.month; $res.sameLengthValue = $c.sameLength; $res.staticValue = $c.static
      return $res
    }
    $res.skipped += ([string]$w.id + ':' + [string]$c.verdict)
  }
  return $res
}
# The single client-readable "comparison basis:" disclosure (D7). Dates only: no widget ids, no raw
# cell values (those go to Write-Host). $monthFallback folds the "full previous month could not be
# confirmed" note into this ONE warning. $null when there is nothing to disclose.
function Get-CompareBasisWarning($pr,$savedCompare,$usedCp,[bool]$monthFallback){
  if($null -eq $pr -or $null -eq $pr.current -or $null -eq $pr.previous){ return $null }
  $same = Test-SameComparePeriod $savedCompare $usedCp
  if($same -and -not $monthFallback){ return $null }
  $cs=[string]$pr.current.start; $ce=[string]$pr.current.end; $ps=[string]$pr.previous.start; $pe=[string]$pr.previous.end
  if($monthFallback){
    $txt = "comparison basis: the full previous calendar month could not be confirmed, so this report compares " + $cs + " to " + $ce + " against the same-length window " + $ps + " to " + $pe + "."
  } else {
    $txt = "comparison basis: this report compares " + $cs + " to " + $ce + " against the preceding " + $ps + " to " + $pe + "."
  }
  if(-not $same){
    # The saved shape is still in meta.savedComparePeriod for an operator who needs it.
    $savedDesc = 'a different setting'
    try {
      $scp = $savedCompare.comparePeriod
      if([string]$scp.type -eq 'DISABLED'){ $savedDesc = 'comparison turned off' }
      elseif([string]$scp.type -eq 'PERIOD' -and $scp.period){ $savedDesc = ("'" + [string]$scp.period + "'") }
      elseif([string]$scp.type -eq 'FROM' -and $scp.start){ $savedDesc = ('a window starting ' + [string]$scp.start) }
    } catch {}
    $txt += (" The dashboard itself is set to " + $savedDesc + ", so figures here may not match a like-for-like view on screen.")
  }
  return $txt
}
# EXTR-aUniformLattice-1 (D3b): FROM is only PROVEN to mean what we need when the compare window is
# ADJACENT to the primary (prevEnd + 1 day == primaryStart). On that domain "same length from this
# date" and "runs to the primary start" coincide, so both readings are safe. Refuse anything else
# rather than silently leaving the measured region.
function New-ComparePeriodFrom($startDate,$primaryStart){
  $inv=[Globalization.CultureInfo]::InvariantCulture
  $ps=$null; $st=$null
  try { $st=[datetime]::ParseExact([string]$startDate,'yyyy-MM-dd',$inv).Date } catch { throw "New-ComparePeriodFrom: unparseable start '$startDate'" }
  try { $ps=[datetime]::ParseExact([string]$primaryStart,'yyyy-MM-dd',$inv).Date } catch { throw "New-ComparePeriodFrom: unparseable primaryStart '$primaryStart'" }
  if($st -ge $ps){ throw "New-ComparePeriodFrom: compare start '$startDate' is not before primary start '$primaryStart'" }
  return [pscustomobject]@{ parentComparePeriod=$null; comparePeriod=[pscustomobject]@{ start=$st.ToString('yyyy-MM-dd',$inv); type='FROM' } }
}
# Are two compare specs the same window? Equivalent only when both are FROM with the same start, or
# both are PERIOD naming the same non-empty period. PERIOD names compare case-insensitively with
# underscores removed, because a saved report carries 'previousMonth' while we send 'PREVIOUS_MONTH'.
# Every other pairing (PERIOD vs FROM, a different FROM, a PERIOD with no period) is a divergence.
function Test-SameComparePeriod($saved,$computed){
  if($null -eq $saved -or $null -eq $computed){ return $false }
  $a=$null; $b=$null
  try { $a=$saved.comparePeriod } catch { $a=$null }
  try { $b=$computed.comparePeriod } catch { $b=$null }
  if($null -eq $a -or $null -eq $b){ return $false }
  if([string]$a.type -eq 'PERIOD' -and [string]$b.type -eq 'PERIOD'){
    $pa=([string]$a.period).Replace('_','').ToUpperInvariant(); $pb=([string]$b.period).Replace('_','').ToUpperInvariant()
    if(-not $pa -or -not $pb){ return $false }
    return ($pa -eq $pb)
  }
  if([string]$a.type -ne 'FROM' -or [string]$b.type -ne 'FROM'){ return $false }
  return ([string]$a.start -eq [string]$b.start)
}
# First numeric cell of a widget's total row -- the smallest stable signal for "did these two date
# specs return the same data". Pure; null when the widget gave nothing usable.
function Get-ProbeCurrentValue($obj){
  if($null -eq $obj){ return $null }
  $edges=@()
  try { $edges=@($obj.data.widget.data.edges) } catch { return $null }
  if($edges.Count -eq 0){ return $null }
  $node=$null
  foreach($e in $edges){ if($e -and $e.node -and $e.node.isTotals){ $node=$e.node; break } }
  if($null -eq $node){ $node=$edges[0].node }
  if($null -eq $node){ return $null }
  $cells=@($node.cells)
  foreach($c in $cells){ if($c -is [double] -or $c -is [int] -or $c -is [long] -or $c -is [decimal]){ return [string]$c } }
  return $null
}
function Resolve-ReportPeriod($dateRange,$anchor){
  $inv=[Globalization.CultureInfo]::InvariantCulture
  # resolverVersion 2 (EXTR-aUniformLattice-1 D4): the accepted domain CHANGED -- STATIC is now
  # resolved (its dates were always given; calling that "unresolved" is what let a static report ship
  # with periodConfidence unconfirmed) and month/-1 is admitted after a live probe proved Swydo's
  # month/-1 is the last COMPLETE month. Leaving the marker at 1 would be a silent algorithm change.
  $out=[ordered]@{ resolverVersion=2; rule='relative-last-complete'
                   anchorDate=(([datetime]$anchor).Date).ToString('yyyy-MM-dd',$inv); primary=$null }
  $p=$null; if($dateRange){ $p=$dateRange.primary }
  if($null -eq $p){ $out.note='unresolved: no primary date range'; return $out }
  if([string]$p.type -eq 'STATIC'){
    $sd=$null; $ed=$null
    try { $sd=[datetime]::ParseExact([string]$p.start,'yyyy-MM-dd',$inv).Date } catch { $sd=$null }
    try { $ed=[datetime]::ParseExact([string]$p.end,'yyyy-MM-dd',$inv).Date } catch { $ed=$null }
    if($null -eq $sd -or $null -eq $ed -or $ed -lt $sd){ $out.note='unresolved: STATIC range unparseable'; return $out }
    $out.rule='static'
    $out.primary=[ordered]@{
      measure='static'; count=0
      startDate=$sd.ToString('yyyy-MM-dd',$inv); endDate=$ed.ToString('yyyy-MM-dd',$inv)
      startYm=$sd.ToString('yyyy-MM',$inv);      endYm=$ed.ToString('yyyy-MM',$inv)
      calendarAligned=(($sd.Day -eq 1) -and ($ed.AddDays(1).Day -eq 1))
    }
    return $out
  }
  if([string]$p.type -ne 'RELATIVE'){ $out.note=('unresolved: type ''' + [string]$p.type + ''''); return $out }
  $n=$null; try{ $n=[double]$p.count }catch{}
  if($n -ne -1){ $out.note=('unresolved: count ''' + [string]$p.count + ''' (only -1 verified)'); return $out }
  $meas=([string]$p.measure).ToLowerInvariant()
  # UNATTENDED DOMAIN (amendment, fatigue must-fix): accepted measure SHRINKS to 'quarter' only.
  # quarter/-1 is the sole live-verified pair; month/-1 and year/-1 cannot be resolved unattended
  # (the last-complete-vs-current-partial semantic needs a credentialed live probe) so they resolve
  # to the null triple. The arithmetic below stays measure-general for the post-probe widening.
  # 'month' admitted by EXTR-aUniformLattice-1 D4: the credentialed live probe U8 asked for has now
  # run. RELATIVE {count:-1, measure:month} and STATIC 2026-07-01..2026-07-31 returned identical
  # values (Clicks current 2591, compare 5277), so Swydo's month/-1 IS the last complete month.
  if(@('quarter','month') -notcontains $meas){ $out.note=('unresolved: measure ''' + [string]$p.measure + ''' (verified domain: quarter/-1, month/-1)'); return $out }
  $a=([datetime]$anchor).Date
  $curStart=New-Object DateTime($a.Year,$a.Month,1); $span=1
  if($meas -eq 'quarter'){ $qm=((([int][math]::Floor(($a.Month-1)/3))*3)+1); $curStart=New-Object DateTime($a.Year,$qm,1); $span=3 }
  elseif($meas -eq 'year'){ $curStart=New-Object DateTime($a.Year,1,1); $span=12 }
  $startDate=$curStart.AddMonths(-1*$span)
  $endDate=$curStart.AddDays(-1)
  $out.primary=[ordered]@{
    measure=$meas; count=-1
    startDate=$startDate.ToString('yyyy-MM-dd',$inv); endDate=$endDate.ToString('yyyy-MM-dd',$inv)
    startYm=$startDate.ToString('yyyy-MM',$inv);      endYm=$endDate.ToString('yyyy-MM',$inv)
    calendarAligned=(($startDate.Day -eq 1) -and ($endDate.AddDays(1).Day -eq 1))
  }
  return $out
}

# ===================== EXTR-aPrevPass-1: the previous period, pulled on its own =====================
# Swydo returns a table's rows for the PRIMARY window and hangs the comparison values on those rows
# (compareCells). A row that exists only in the comparison window - a conversion action counted in
# October and excluded in November, a paused campaign, a keyword that stopped serving - has no current
# row to hang on, so it never reached the extraction. Verified live 2026-12-08 (Rentex): October's
# 'Local actions - Directions' conversions were in the account total and in no breakdown row, which made
# the November report misread a definition change.
# The fix pulls every dimensioned data widget a second time with the previous window as the PRIMARY,
# then (a) appends each previous-only row (current = 0 for additive metrics, $null otherwise; compare =
# the previous value; previousOnly = $true) and (b) audits the rows both pulls share: the separate
# pull's value must equal the comparison column's value.
# A missing current value may read as 0 ONLY for a metric the analyzer would SUM: Analyze-SwydoReport.ps1
# Test-Additive AND Test-Summable (the stricter of the two). Both judge Get-MetricPart, i.e. the id split
# on its FIRST colon, lowercased - so 'facebook-ads:costPerActionType::link_click' is judged on
# 'costperactiontype::link_click', never on 'link_click'. Copied, not dot-sourced (the extractor must not
# load the analyzer); Test-Extractor's parity suite runs both over every fixture id. Keep in step.
function Get-PrevPassMetricPart($id){
  if($null -eq $id){ return '' }
  $sp=([string]$id -split ':',2)
  $p=$sp[0]; if($sp.Count -gt 1){ $p=$sp[1] }
  return $p.ToLower()
}
function Test-PrevPassAdditive($id){
  $p = Get-PrevPassMetricPart $id
  # analyzer Test-Additive
  if($p -match 'reach|frequency|ctr|_rate|average|avg|position|rank|roas|aov|cpc|cpm|cpa|cpl|share|score|cost_per|costper'){ return $false }
  if($p -notmatch 'impression|click|conversion|lead|spend|cost_micros|(^|_)cost$|session|user|order|send|open|revenue|(^|_)call|phone_call|amount_spent|value'){ return $false }
  # analyzer Test-Summable
  if($p -match 'per[_a-z]'){ return $false }
  if($p -match 'reach|frequency|unique|users?$|ctr|_rate$|rate$|average|avg|position|rank|roas|aov|cpc|cpm|cpa|cpl|share|score|cost_per|costper|(^|_)ratio$'){ return $false }
  return [bool]($p -match 'impression|click|conversion|lead|spend|cost_micros|(^|_)cost$|session|order|send|open|revenue|(^|_)call|phone_call|amount_spent|conversions?_value|conversion_value|purchase|bounce')
}
# Time buckets differ between two windows BY DESIGN (October's days are not November's), so a time
# dimension is never re-read. Wider than Test-TrendTimeWidget, which stays month/week/date/day on purpose:
# the trend pull reads its matches as MONTH buckets, and a Quarter or Year table is not one.
function Test-PrevPassTimeDimension($dimNames){
  if(Test-TrendTimeWidget $dimNames){ return $true }
  foreach($d in @($dimNames)){
    if([string]$d -match '(?i)(^|[^a-z])(quarter|year|hour|minute|weekday|yearmonth|yearweek|yearquarter|isoweek|isoyear|isoyearisoweek|dayofweek|dayofmonth|dayofyear|hourofday|datehour|datehourminute|monthofyear|weekofyear|quarterofyear)([^a-z]|$)'){ return $true }
  }
  return $false
}
# Names plus the tail of each id ('google-analytics-4:yearMonth' -> 'yearMonth'): a display name can be
# renamed by the report author, the field id cannot.
function Get-PrevPassDimTerms($names,$ids){
  $t=@(@($names) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
  foreach($i in @($ids)){ if($i){ $t += ([string]$i -split ':')[-1] } }
  return ,@($t)
}
# Normalize-Widget's dateRangeInherited rule on the RAW widget node: a dateRange that is present and not
# PARENT is the widget's own range, whose comparison column is not the report's previous window.
function Test-WidgetOwnDateRange($rawWidget){
  if($null -eq $rawWidget -or $null -eq $rawWidget.PSObject -or -not $rawWidget.PSObject.Properties['dateRange']){ return $false }
  $pt=$null; try { if($rawWidget.dateRange -and $rawWidget.dateRange.primary){ $pt=[string]$rawWidget.dateRange.primary.type } } catch { $pt=$null }
  return (-not ($pt -eq 'PARENT'))
}
# One dimension cell -> its identity. The cell's own id(s) when it carries any (a renamed campaign stays
# the same campaign; two campaigns sharing a name stay two), else its display label. Tagged, so an id
# can never equal a label, and joined with U+001F, so no label character can forge a separator
# (the old '|' -> '/' escape made 'A|B' and 'A/B' one key).
function Test-PrevPassIdProperty($p){
  if($null -eq $p -or $p.Name -cnotmatch '^(id|Id|ID)$|_id$|_ID$|[a-z]Id$'){ return $false }
  $v=$p.Value
  return [bool]($null -ne $v -and ($v -is [string] -or $v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal]) -and ([string]$v) -ne '')
}
function Get-PrevPassCellKey($c,[bool]$useIds){
  if($useIds -and $null -ne $c -and $c -isnot [string] -and $null -ne $c.PSObject){
    $ids=@()
    foreach($p in $c.PSObject.Properties){ if(Test-PrevPassIdProperty $p){ $ids += ([string]$p.Name + '=' + [string]$p.Value) } }
    if($ids.Count -gt 0){ return ('id:' + ((@($ids) | Sort-Object) -join ';')) }
  }
  return ('label:' + [string](DimName $c))
}
# EXTR-aMatchedShape-1. A cell that names nothing: no cell, a blank label, or DimName's '(group)' (a
# cell with no string property, e.g. a grouped cell listing several campaigns). Judged on the LABEL
# alone and the same way for a raw cell and a normalized string, so an id cannot hide a blank label.
function Test-PrevPassBlankCell($c){
  if($null -eq $c){ return $true }
  $v=$null
  if($c -is [string]){ $v=$c } else { $v=DimName $c }
  return [bool]($null -eq $v -or [string]::IsNullOrWhiteSpace([string]$v) -or [string]$v -eq '(group)')
}
# The sorted id property NAMES a cell carries ('' for none): one position keys by id only when every
# named cell on both sides carries the same set (a cell with an extra customer_id would never match).
function Get-PrevPassCellIdNames($c){
  if($null -eq $c -or $c -is [string] -or $null -eq $c.PSObject){ return '' }
  $names=@(); foreach($p in $c.PSObject.Properties){ if(Test-PrevPassIdProperty $p){ $names += [string]$p.Name } }
  return ((@($names) | Sort-Object) -join ';')
}
# $idBasis: one bool for every position, or one per position (EXTR-aMatchedShape-1 S1). A blank cell
# keys as 'blank:' on both sides whatever the basis.
function Get-PrevPassRowKey($cells,[int]$nd,$idBasis){
  $arr=@($cells)
  $ib=@($idBasis)
  if($ib.Count -ne 1 -and $ib.Count -ne $nd){ throw "Get-PrevPassRowKey: idBasis has $($ib.Count) entries for $nd dimension(s)" }
  $parts=@(for($i=0;$i -lt $nd;$i++){
    $cv=$null; if($i -lt $arr.Count){ $cv=$arr[$i] }
    $bi=$ib[0]; if($ib.Count -eq $nd){ $bi=$ib[$i] }
    if(Test-PrevPassBlankCell $cv){ 'blank:' } else { Get-PrevPassCellKey $cv ([bool]$bi) }
  })
  return ($parts -join [string][char]0x1F)
}
# Per-position id basis (S1): ids only when the current raw cells are aligned with the rows and every
# NAMED cell at that position, on both sides, carries the same non-empty set of id property names.
function Get-PrevPassIdBasis($curCells,$prevCells,[int]$nd,[bool]$rawAligned){
  $out=@(for($i=0;$i -lt $nd;$i++){
    $ok=$rawAligned; $sig=$null; $seen=$false
    if($ok){
      foreach($side in @(,$curCells) + @(,$prevCells)){
        foreach($rc in @($side)){
          $ca=@($rc); $cv=$null; if($i -lt $ca.Count){ $cv=$ca[$i] }
          if(Test-PrevPassBlankCell $cv){ continue }
          $s=Get-PrevPassCellIdNames $cv
          if($s -eq ''){ $ok=$false; break }
          if($null -eq $sig){ $sig=$s } elseif($sig -ne $s){ $ok=$false; break }
          $seen=$true
        }
        if(-not $ok){ break }
      }
    }
    [bool]($ok -and $seen)
  })
  return ,@($out)
}
# Display-rounding allowance for "these rows sum to that total": half a unit in the 2nd decimal per
# summed figure, plus 1e-6 relative for float accumulation. A top-N cut drops whole rows, which is far
# outside this unless the dropped rows are themselves rounding noise.
function Test-PrevPassSumMatches($sum,$total,[int]$n){
  $tol = 0.005 * ([double]$n + 1) + 1e-6 * [math]::Abs([double]$total)
  return ([math]::Abs([double]$sum - [double]$total) -le $tol)
}
function Test-PrevPassSumWithin($sum,$total,[int]$n){
  $tol = 0.005 * ([double]$n + 1) + 1e-6 * [math]::Abs([double]$total)
  return ([double]$sum -le ([double]$total + $tol))
}
function New-PrevPassResult($widgetId){
  return [ordered]@{ widgetId=$widgetId; status='skipped'; reason=$null; rowsAdded=0; rowsCompared=0; valueMismatches=0; totalMismatch=$false }
}
# Decide BEFORE spending the per-widget budget: from the CURRENT pull's raw object and its outcome record.
# $null = re-read it. Otherwise a result record (New-PrevPassResult shape) with the reason it is not re-read.
function Get-PrevPassPreSkip($obj,$outcome,$widgetId){
  $res=New-PrevPassResult $widgetId
  $wn=$null; try { $wn=$obj.data.widget } catch { $wn=$null }
  $dn=@(); $di=@()
  try { if($wn -and $wn.dims -and $wn.dims.edges){ foreach($e in @($wn.dims.edges)){ if($e -and $e.node){ $dn += [string]$e.node.name; $di += [string]$e.node.id } } } } catch { $dn=@() }
  if($dn.Count -eq 0){ $res.reason='no-dimensions'; return $res }
  if(Test-PrevPassTimeDimension (Get-PrevPassDimTerms $dn $di)){ $res.reason='time-dimension'; return $res }
  if(Test-WidgetOwnDateRange $wn){ $res.reason='own-date-range'; return $res }
  if($null -eq $outcome){ $res.status='incomplete'; $res.reason='current-incomplete'; return $res }
  if([bool]$outcome.truncated -or [bool]$outcome.hasNextPage){ $res.status='incomplete'; $res.reason='current-truncated'; return $res }
  if(@('filled','empty-resolved') -notcontains [string]$outcome.outcome -or [string]$outcome.reason -eq 'partial-pages'){ $res.status='incomplete'; $res.reason='current-incomplete'; return $res }
  return $null
}
# Pure: merges one previous-window GraphQL object into ONE normalized widget (mutates $normW.rows) and
# returns a record of what it did. -DefineOnly testable with synthetic objects.
# Statuses: ok | skipped (not applicable: not-data, no-dimensions, time-dimension, own-date-range) |
# incomplete | non-exhaustive | ambiguous-keys. Every status but ok/skipped is a widget NOT checked.
function Merge-PreviousPeriodRows($normW,$prevObj){
  $res=New-PrevPassResult $(if($normW){[string]$normW.id}else{$null})
  if($null -eq $normW -or [string]$normW.kind -ne 'data'){ $res.reason='not-data'; return $res }
  $dimNames=@($normW.dimensions | Where-Object { $null -ne $_ })
  if($dimNames.Count -eq 0){ $res.reason='no-dimensions'; return $res }
  $dimRefs=@($normW.dimensionRefs)
  $dimIds=@($dimRefs | Where-Object { $_ } | ForEach-Object { [string]$_.id })
  if(Test-PrevPassTimeDimension (Get-PrevPassDimTerms $dimNames $dimIds)){ $res.reason='time-dimension'; return $res }   # buckets differ by design
  if(($null -ne $normW.dateRangeInherited) -and -not [bool]$normW.dateRangeInherited){ $res.reason='own-date-range'; return $res }
  # The CURRENT table must be whole before anything is called "previous only": a row missing from a
  # truncated or failed current pull may simply be a row we never received.
  if($normW.pageInfo -and ([bool]$normW.pageInfo.truncated -or [bool]$normW.pageInfo.hasNextPage)){ $res.status='incomplete'; $res.reason='current-truncated'; return $res }
  if(@('filled','empty-resolved') -notcontains [string]$normW.fetchOutcome -or -not [bool]$normW.pagesComplete){ $res.status='incomplete'; $res.reason='current-incomplete'; return $res }
  if($null -eq $prevObj){ $res.status='incomplete'; $res.reason='no-previous-response'; return $res }
  $edges=@(); try { $edges=@($prevObj.data.widget.data.edges | Where-Object { $null -ne $_ -and $null -ne $_.node }) } catch { $edges=@() }
  $pmets=@(); try { $pmets=@($prevObj.data.widget.metrics.edges | ForEach-Object { $_.node }) } catch { $pmets=@() }
  $pdims=@(); try { $pdims=@($prevObj.data.widget.dims.edges | ForEach-Object { $_.node.name }) } catch { $pdims=@() }
  $cmets=@($normW.metrics)
  if($edges.Count -eq 0){ $res.status='ok'; $res.reason='previous-empty'; return $res }
  if($pmets.Count -ne $cmets.Count){ $res.status='incomplete'; $res.reason='metric-mismatch'; return $res }
  for($j=0;$j -lt $cmets.Count;$j++){ if([string]$pmets[$j].id -ne [string]$cmets[$j].id){ $res.status='incomplete'; $res.reason='metric-mismatch'; return $res } }
  if($pdims.Count -ne $dimNames.Count){ $res.status='incomplete'; $res.reason='dimension-mismatch'; return $res }
  $nd=$dimNames.Count
  # EXTR-aMatchedShape-1 S5: the previous pull must break down by the SAME dimensions, in the same
  # order - by id where both sides carry one, else by name. A count match alone let a reordered or
  # swapped breakdown key every row differently.
  $shpPdNodes=@(); try { $shpPdNodes=@($prevObj.data.widget.dims.edges | ForEach-Object { $_.node }) } catch { $shpPdNodes=@() }
  for($i=0;$i -lt $nd;$i++){
    $shpCid=''; $shpCnm=[string]$dimNames[$i]
    if($i -lt $dimRefs.Count -and $dimRefs[$i]){ $shpCid=[string]$dimRefs[$i].id; if($dimRefs[$i].name){ $shpCnm=[string]$dimRefs[$i].name } }
    $shpPid=''; $shpPnm=''
    if($i -lt $shpPdNodes.Count -and $shpPdNodes[$i]){ $shpPid=[string]$shpPdNodes[$i].id; $shpPnm=[string]$shpPdNodes[$i].name }
    if($shpCid -ne '' -and $shpPid -ne ''){ if($shpCid -ne $shpPid){ $res.status='incomplete'; $res.reason='dimension-mismatch'; return $res } }
    elseif($shpCnm -ne $shpPnm){ $res.status='incomplete'; $res.reason='dimension-mismatch'; return $res }
  }
  $rowsArr=@($normW.rows | Where-Object { $null -ne $_ })
  # Cell ids live on the RAW cells; rows[i] was built from raw edges[i]. Only when that alignment holds
  # can ids be used, and then per position and on BOTH sides (Get-PrevPassIdBasis).
  $rawEdges=@(); try { $rawEdges=@($normW.raw.data.edges) } catch { $rawEdges=@() }
  $rawAligned=($rawEdges.Count -eq $rowsArr.Count)
  # ---- collect both sides' dimension cells before keying anything ----
  $curTotal=$null; $curData=@(); $shpCurCells=@()
  for($ri=0;$ri -lt $rowsArr.Count;$ri++){
    $r=$rowsArr[$ri]
    if([string]$r.kind -eq 'total'){ if($null -eq $curTotal){ $curTotal=$r }; continue }
    if([string]$r.kind -ne 'data'){ continue }
    if($rawAligned){ $shpCurCells += ,@($rawEdges[$ri].node.cells) } else { $shpCurCells += ,@($r.dimensions.Values) }
    $curData += ,$r
  }
  $prevTotal=$null; $shpPrevNodes=@()
  foreach($e in $edges){
    $node=$e.node
    if($node.isSubtotals){ continue }
    if($node.isTotals){ if($null -eq $prevTotal){ $prevTotal=$node }; continue }
    $shpPrevNodes += ,$node
  }
  # S6: every previous row must carry one cell per dimension and per metric; one cell short shifts the
  # metrics left and the sum checks below cannot see it.
  $shpWant=$nd + $cmets.Count
  foreach($node in (@($shpPrevNodes) + @(@($prevTotal) | Where-Object { $null -ne $_ }))){
    if(@($node.cells).Count -ne $shpWant){ $res.status='incomplete'; $res.reason='cell-count-mismatch'; return $res }
  }
  $shpPrevCells=@(foreach($node in $shpPrevNodes){ ,@($node.cells) })
  # S2: a position that names nothing on one side but names something on the other cannot be keyed
  # alike. QCU November 2026: October's 'Location / Campaign name' rows carried a grouped campaign cell
  # (two campaigns ran), November's named its one campaign, and every October row read as gone.
  # Judged only when both sides have data rows: an empty side has nothing to mis-key.
  if($curData.Count -gt 0 -and $shpPrevNodes.Count -gt 0){
    for($i=0;$i -lt $nd;$i++){
      $shpCurAll=$true; foreach($rc in $shpCurCells){ $ca=@($rc); $cv=$null; if($i -lt $ca.Count){ $cv=$ca[$i] }; if(-not (Test-PrevPassBlankCell $cv)){ $shpCurAll=$false; break } }
      $shpPrevAll=$true; foreach($rc in $shpPrevCells){ $ca=@($rc); $cv=$null; if($i -lt $ca.Count){ $cv=$ca[$i] }; if(-not (Test-PrevPassBlankCell $cv)){ $shpPrevAll=$false; break } }
      if($shpCurAll -ne $shpPrevAll){ $res.status='incomplete'; $res.reason='key-shape-mismatch'; return $res }
    }
  }
  $shpBasis=Get-PrevPassIdBasis $shpCurCells $shpPrevCells $nd ([bool]$rawAligned)
  # ---- index both sides; a key seen twice on EITHER side makes every match a guess ----
  $curIdx=@{}; $shpCurKeys=@(); $dup=$false
  for($ci=0;$ci -lt $curData.Count;$ci++){
    $k=Get-PrevPassRowKey $shpCurCells[$ci] $nd $shpBasis
    if($curIdx.ContainsKey($k)){ $dup=$true } else { $curIdx[$k]=$curData[$ci] }
    $shpCurKeys += $k
  }
  $prevIdx=@{}; $prevData=@()
  for($pi=0;$pi -lt $shpPrevNodes.Count;$pi++){
    $node=$shpPrevNodes[$pi]
    $k=Get-PrevPassRowKey $shpPrevCells[$pi] $nd $shpBasis
    if($prevIdx.ContainsKey($k)){ $dup=$true } else { $prevIdx[$k]=$node }
    $prevData += ,([pscustomobject]@{ key=$k; node=$node })
  }
  if($dup){ $res.status='ambiguous-keys'; $res.reason='ambiguous-keys'; return $res }
  # ---- audit: the separate pull must equal the comparison column, on the total and on shared rows ----
  if($null -ne $curTotal -and $null -ne $prevTotal){
    $mv=@($curTotal.metrics.Values)
    for($j=0;$j -lt $cmets.Count -and $j -lt $mv.Count;$j++){
      $pv=$prevTotal.cells[$nd+$j]; $cv=$mv[$j].compare
      if((Test-ProbeNumeric $pv) -and (Test-ProbeNumeric $cv) -and -not (Test-ProbeNumberEqual $pv $cv)){ $res.totalMismatch=$true; break }
    }
  }
  $cands=@(); $shpMatched=@{}
  foreach($pd in $prevData){
    $node=$pd.node
    if($curIdx.ContainsKey($pd.key)){
      $shpMatched[$pd.key]=$true
      $res.rowsCompared=[int]$res.rowsCompared+1
      $mv=@($curIdx[$pd.key].metrics.Values)
      for($j=0;$j -lt $cmets.Count -and $j -lt $mv.Count;$j++){
        $pv=$node.cells[$nd+$j]; $cv=$mv[$j].compare
        if((Test-ProbeNumeric $pv) -and (Test-ProbeNumeric $cv) -and -not (Test-ProbeNumberEqual $pv $cv)){ $res.valueMismatches=[int]$res.valueMismatches+1; break }
      }
      continue
    }
    $any=$false
    for($j=0;$j -lt $cmets.Count;$j++){ $pv=$node.cells[$nd+$j]; if((Test-ProbeNumeric $pv) -and [double]$pv -ne 0){ $any=$true; break } }
    if($any){ $cands += ,$node }
  }
  # ---- EXTR-aMatchedShape-1: before calling anything previous-only, prove the keys line up. These run
  # only when there ARE candidates, so a table with nothing to add is never refused by them. ----
  if($cands.Count -gt 0){
    # S4: a candidate that names nothing at a position the CURRENT side names cannot be told apart from
    # a current row. A position blank on every current row (QCU's 'Bidding strategy status', empty in
    # both months) keys 'blank:' alike on both sides and is no evidence of a mis-key.
    $shpCurNamed=@(for($i=0;$i -lt $nd;$i++){
      $hit=$false; foreach($rc in $shpCurCells){ $ca=@($rc); $cv=$null; if($i -lt $ca.Count){ $cv=$ca[$i] }; if(-not (Test-PrevPassBlankCell $cv)){ $hit=$true; break } }
      $hit
    })
    foreach($cn in $cands){
      $ca=@($cn.cells)
      for($i=0;$i -lt $nd;$i++){ $cv=$null; if($i -lt $ca.Count){ $cv=$ca[$i] }; if($shpCurNamed[$i] -and (Test-PrevPassBlankCell $cv)){ $res.status='incomplete'; $res.reason='key-shape-mismatch'; return $res } }
    }
    # S7: a current row that HAS a previous value must be in the previous pull; one that is not means
    # the two pulls key that row differently.
    $shpAnyCmp=$false
    for($ci=0;$ci -lt $curData.Count;$ci++){
      $hasCmp=$false
      foreach($mv in @($curData[$ci].metrics.Values)){ if(Test-ProbeNumeric $mv.compare){ $shpAnyCmp=$true; if([double]$mv.compare -ne 0){ $hasCmp=$true } } }
      if($hasCmp -and -not $shpMatched.ContainsKey($shpCurKeys[$ci])){ $res.status='incomplete'; $res.reason='key-shape-mismatch'; return $res }
    }
    # S8: with no comparison column to cross-check against, a table where no row matched at all is
    # more likely mis-keyed than wholly replaced. Not checked, never guessed.
    if(-not $shpAnyCmp -and $curData.Count -gt 0 -and [int]$res.rowsCompared -eq 0){ $res.status='incomplete'; $res.reason='no-shared-rows'; return $res }
  }
  $res.status='ok'
  if($cands.Count -eq 0){ return $res }
  # ---- exhaustiveness: a table may show a top-N cut. A row that merely fell below the cut is NOT
  # previous-only, so rows are added only when, on every summable metric both totals carry, each side's
  # rows sum to its own total, and the merged comparison column stays within the comparison total. ----
  $sumIdx=@(for($j=0;$j -lt $cmets.Count;$j++){ if(Test-PrevPassAdditive $cmets[$j].id){ $j } })
  if($sumIdx.Count -eq 0){ $res.status='non-exhaustive'; $res.reason='no-summable-metric'; return $res }
  if($null -eq $curTotal -and $curData.Count -gt 0){ $res.status='non-exhaustive'; $res.reason='current-no-total'; return $res }
  if($null -eq $prevTotal){ $res.status='non-exhaustive'; $res.reason='previous-no-total'; return $res }
  $curTv=@(); if($null -ne $curTotal){ $curTv=@($curTotal.metrics.Values) }
  $checked=0
  foreach($j in $sumIdx){
    # current side (an empty current table has no total and nothing a cut could hide)
    if($null -ne $curTotal){
      $tv=$null; if($j -lt $curTv.Count){ $tv=$curTv[$j].current }
      if(Test-ProbeNumeric $tv){
        $s=0.0; foreach($r in $curData){ $rv=@($r.metrics.Values); if($j -lt $rv.Count -and (Test-ProbeNumeric $rv[$j].current)){ $s+=[double]$rv[$j].current } }
        if(-not (Test-PrevPassSumMatches $s $tv $curData.Count)){ $res.status='non-exhaustive'; $res.reason='current-rows-not-total'; return $res }
        $checked++
      }
    }
    # previous side
    $ptv=$prevTotal.cells[$nd+$j]
    if(Test-ProbeNumeric $ptv){
      $s=0.0; foreach($pd in $prevData){ $pv=$pd.node.cells[$nd+$j]; if(Test-ProbeNumeric $pv){ $s+=[double]$pv } }
      if(-not (Test-PrevPassSumMatches $s $ptv $prevData.Count)){ $res.status='non-exhaustive'; $res.reason='previous-rows-not-total'; return $res }
      $checked++
    }
    # merged comparison column vs the comparison total (the current total's compare cell, else the
    # previous pull's own total)
    $ctv=$null; if($null -ne $curTotal -and $j -lt $curTv.Count){ $ctv=$curTv[$j].compare }
    if(-not (Test-ProbeNumeric $ctv)){ $ctv=$ptv }
    if(Test-ProbeNumeric $ctv){
      $s=0.0; $n=0
      foreach($r in $curData){ $rv=@($r.metrics.Values); if($j -lt $rv.Count -and (Test-ProbeNumeric $rv[$j].compare)){ $s+=[double]$rv[$j].compare }; $n++ }
      foreach($cn in $cands){ $pv=$cn.cells[$nd+$j]; if(Test-ProbeNumeric $pv){ $s+=[double]$pv }; $n++ }
      if(-not (Test-PrevPassSumWithin $s $ctv $n)){ $res.status='non-exhaustive'; $res.reason='compare-exceeds-total'; return $res }
    }
  }
  if($checked -eq 0){ $res.status='non-exhaustive'; $res.reason='totals-unreadable'; return $res }
  # ---- commit ----
  if($null -eq $normW.rows){ $normW.rows=[System.Collections.ArrayList]@() }
  elseif($normW.rows -isnot [System.Collections.ArrayList]){ $normW.rows=[System.Collections.ArrayList]@(@($normW.rows)) }
  $ord=@($normW.rows).Count
  foreach($node in $cands){
    $dvals=@(for($i=0;$i -lt $nd;$i++){ DimName $node.cells[$i] })
    $dmap=[ordered]@{}
    for($i=0;$i -lt $nd;$i++){
      $dn=$dimNames[$i]; $di=$null
      if($i -lt $dimRefs.Count -and $dimRefs[$i]){ $dn=$dimRefs[$i].name; $di=$dimRefs[$i].id }
      $kk=Uniq-Key $dmap $dn $di $i; $dmap[$kk]=$dvals[$i]
    }
    $mmap=[ordered]@{}
    for($j=0;$j -lt $cmets.Count;$j++){
      $ck=[string]$cmets[$j].cellKey; if(-not $ck){ $ck=Uniq-Key $mmap $cmets[$j].name $cmets[$j].id $j }
      $pv=$node.cells[$nd+$j]
      $cur=$null; if((Test-ProbeNumeric $pv) -and (Test-PrevPassAdditive $cmets[$j].id)){ $cur=0 }
      $mmap[$ck]=[ordered]@{ current=$cur; compare=$pv }
    }
    [void]$normW.rows.Add([ordered]@{ kind='data'; dimensions=$dmap; metrics=$mmap; rowKey=(Get-RowKey $ord $dvals); previousOnly=$true })
    $ord++; $res.rowsAdded=[int]$res.rowsAdded+1
  }
  return $res
}
# Fold one widget's result into meta.previousPass. Not-applicable skips (not data, no breakdown, a time
# breakdown) are silent; own-date-range is listed but is not a gap in THIS check; every other non-ok
# status is a widget not checked, which the run turns into a client-readable warning.
function Add-PrevPassResult($prevPass,$mr){
  if($null -eq $mr){ return }
  if([string]$mr.status -eq 'skipped' -and @('time-dimension','no-dimensions','not-data') -contains [string]$mr.reason){ return }
  $prevPass.widgets += ,$mr
  $prevPass.rowsAdded = [int]$prevPass.rowsAdded + [int]$mr.rowsAdded
  if(@('ok','skipped') -notcontains [string]$mr.status){
    $why=[string]$mr.reason; if(-not $why){ $why=[string]$mr.status }
    if([string]$mr.status -eq 'non-exhaustive'){ $why = 'non-exhaustive/' + $why }
    $prevPass.widgetsNotChecked += ([string]$mr.widgetId + ':' + $why)
  }
  if([int]$mr.valueMismatches -gt 0 -or $mr.totalMismatch){ $prevPass.widgetsWithMismatch += [string]$mr.widgetId }
}
# EXTR-aPrevPass-1: -Period 'YYYY-MM' -> the pinned calendar month. Pure and above the -DefineOnly return,
# so it is testable and the run body can call it BEFORE any network call. $null for an empty -Period;
# throws on a malformed value or a month that has not ended by $now (the current or a future month).
function Resolve-PeriodPin($periodText,$now){
  $p=[string]$periodText
  if([string]::IsNullOrWhiteSpace($p)){ return $null }
  $p=$p.Trim()
  if($p -notmatch '^[0-9]{4}-(0[1-9]|1[0-2])$'){ throw "-Period must be YYYY-MM (got '$p')" }
  $inv=[Globalization.CultureInfo]::InvariantCulture
  $ms=$null; try { $ms=[datetime]::ParseExact($p + '-01','yyyy-MM-dd',$inv).Date } catch { throw "-Period must be YYYY-MM (got '$p')" }
  $today=([datetime]$now).Date
  $curStart=New-Object DateTime($today.Year,$today.Month,1)
  if($ms -ge $curStart){ throw "-Period $p is not a complete month yet (the current or a future month)" }
  return [ordered]@{ period=$p; start=$ms.ToString('yyyy-MM-dd',$inv); end=$ms.AddMonths(1).AddDays(-1).ToString('yyyy-MM-dd',$inv) }
}
# The STATIC report range a pin replaces the saved one with; the saved time zone is kept.
function New-PinnedDateRange($pin,$savedDr){
  $tz=$null; try { if($savedDr){ $tz=$savedDr.timeZone } } catch { $tz=$null }
  return [pscustomobject]@{ parent=$null; primary=[pscustomobject]@{ start=[string]$pin.start; end=[string]$pin.end; type='STATIC' }; comparison=$null; baseDate=$null; timeZone=$tz }
}

if($DefineOnly){ return }   # dot-source stops here (functions loaded, nothing run)

# ================================ run ================================
if(-not $ShareUrl){ throw "ShareUrl is required" }
# EXTR-aPrevPass-1: a bad -Period fails here, before the first network call (and before OutDir exists).
$script:periodPin = Resolve-PeriodPin $Period (Get-Date)
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
Reset-FetchState
$script:fetchPlan       = Get-FetchPlan $MaxWaitSec
$script:runWaitCapSec = $MaxTotalWaitSec
$script:fetchOpt        = @{ plan=$script:fetchPlan; maxWaitSec=$MaxWaitSec }
$script:probeOpt        = @{ plan=$script:fetchPlan; maxWaitSec=$script:fetchPlan.probeMaxWaitSec }
$script:outcomes        = [System.Collections.ArrayList]@()

# 1. resolve share key + report id
$html = Invoke-RestMethod -Uri $ShareUrl -TimeoutSec $script:httpTimeoutSec
if ($html -match 'app\.swydo\.com/g/([^/]+)/reports/([A-Za-z0-9_-]+)') { $script:key=$Matches[1]; $reportId=$Matches[2] }
else { throw "Could not find the 'app.swydo.com/g/<key>/reports/<id>' iframe in the share page (bad/expired link, or password required?)" }   # never interpolate $ShareUrl - it carries the share key
Write-Host ("key=***  reportId={0}" -f $reportId)   # never echo the raw share key (it is the Basic-auth credential)

# 2. JWT
$script:jwt = Mint-Jwt; $script:jwtAt = Get-Date

# 3. websocket
if(-not (Connect-Ws)){ throw "no socketId from wss://ws.swydo.com" }
Write-Host "socketId=$script:socketId"

# 4. structure
$structQ='query($id:ID!){report(id:$id){id name subtitle orientation custom client{id name} author{id name email} dateRange compareDateRange sections{id name isHidden} widgets{edges{node{id visual{id} section{id} source{id parts{provider{id name}}}}}} team{name}}}'
$structRaw = Invoke-GQL $structQ @{id=$reportId} -NoRetry
$s = ($structRaw | ConvertFrom-Json).data.report
if(-not $s){ throw "structure query returned no report: $structRaw" }
# EXTR-aPrevPass-1: -Period (validated above, Resolve-PeriodPin) pins the report to one calendar month.
# The dashboard's saved range goes to meta.savedDateRange (with meta.periodPinned) and is replaced by a
# STATIC month, which Resolve-ReportPeriod resolves and the month-compare probe (D6b) then proves exactly
# as for a saved static month.
$savedDateRange = $s.dateRange
if($script:periodPin){
  $s.dateRange = New-PinnedDateRange $script:periodPin $savedDateRange
  Write-Host ("period pinned by -Period: " + $s.dateRange.primary.start + ".." + $s.dateRange.primary.end)
}
$script:dr=$s.dateRange; $script:cp=$s.compareDateRange
$script:drResolved = Resolve-ReportPeriod $s.dateRange (Get-Date)   # U8: anchor = structure-fetch moment
# EXTR-aUniformLattice-1: compute OUR OWN compare window and pass it explicitly at the report fetch
# site. $script:cp deliberately KEEPS the report's saved spec, because Probe-WidgetMonths, trend
# discovery, the trend pull and the field probe all pass $null and INHERIT it -- mutating it here
# would silently change every trend fetch, and the trend path reads a rejected fetch as proof that
# history does not exist.
$script:reportCp   = $null                       # the computed compare, or $null if we could not build one
$script:compareBasis = 'untrusted'               # fail closed by default; earned, not assumed
$script:periodResolved = $null
$rp = $script:drResolved.primary
if($rp -and $rp.startDate -and $rp.endDate){
  $prevWin = Get-PreviousWindow $rp.startDate $rp.endDate
  if($prevWin){
    try {
      $script:reportCp = New-ComparePeriodFrom $prevWin.start $rp.startDate
      $script:compareBasis = 'computed'
      # Window lengths, in days:
      #   lengthDays         - kept for compatibility; it is the CURRENT window's length. On the
      #                        same-length path it is also the previous window's length, but on the
      #                        previous-calendar-month path it is NOT (Nov 30 days vs Oct 31 days).
      #   currentLengthDays  - the current window's length (== lengthDays).
      #   previousLengthDays - the previous window's length; == lengthDays on the same-length path,
      #                        the previous month's own length on the calendar-month path.
      $script:periodResolved = [ordered]@{
        current  = [ordered]@{ start=[string]$rp.startDate; end=[string]$rp.endDate }
        previous = [ordered]@{ start=[string]$prevWin.start; end=[string]$prevWin.end }
        lengthDays = [int]$prevWin.lengthDays
        currentLengthDays = [int]$prevWin.lengthDays
        previousLengthDays = [int]$prevWin.lengthDays
        basis = 'previous-period'
        anchorDate = [string]$script:drResolved.anchorDate
      }
    } catch { $script:reportCp = $null; $script:compareBasis = 'untrusted' }
  }
}
# One-calendar-month primary -> compare against the full previous calendar month. Tentative until the
# D6b probe proves Swydo's PREVIOUS_MONTH returns exactly that window; on failure we fall back to the
# same-length window above ($script:sameLengthCp) and disclose it.
$script:monthCompare = $false
$script:monthCompareFallback = $null
$script:sameLengthCp = $script:reportCp
$script:sameLengthPrev = $null
$pm = Get-MonthCompareWindow $rp $script:compareBasis
if($pm){ Enter-MonthComparePath $pm }
if($script:compareBasis -eq 'untrusted'){
  $note = 'unresolved'
  if($script:drResolved.note){ $note = [string]$script:drResolved.note }
  $warnCompare = "period NOT proven ($note): the previous-period column comes from the report's own saved compare setting, which this tool cannot verify. Comparisons are suppressed downstream."
} else {
  $warnCompare = $null
}
if($script:drResolved.primary){ Write-Host ("period resolved: {0}..{1}" -f $script:drResolved.primary.startYm, $script:drResolved.primary.endYm) }
$script:secMap=@{}; if($s.sections){ $s.sections | ForEach-Object { $script:secMap[$_.id]=$_.name } }
# S6: isHidden was already requested by the structure query and discarded here. Parallel map rather than
# a richer secMap value, because secMap's value is read as a NAME at the normalize site.
$script:secHidden=@{}; if($s.sections){ $s.sections | ForEach-Object { $script:secHidden[$_.id]=[bool]$_.isHidden } }
# full provider inventory (from the UNFILTERED structure) so downstream always knows what exists,
# even when --platform pulls a subset (additive-in-facts; a filtered report can't look complete).
$providerInventory = @($s.widgets.edges | ForEach-Object { @($_.node.source.parts | ForEach-Object { $_.provider.id }) } | Where-Object { $_ } | Sort-Object -Unique)
$platFilter = Parse-PlatformFilter $Platform
$widsAll = @($s.widgets.edges | ForEach-Object { $n=$_.node; @{ id=$n.id; visual=$n.visual.id; section=$n.section.id; provs=@($n.source.parts | ForEach-Object { $_.provider.id } | Where-Object { $_ }) } })
if($platFilter.Count -gt 0){ $wids = @($widsAll | Where-Object { ($_.visual -in @('TEXT','PAGE_BREAK')) -or (Test-ProviderMatch $_.provs $platFilter) }) } else { $wids = $widsAll }
Write-Host ("report: {0} | widgets: {1}{2}" -f $s.name, $wids.Count, $(if($platFilter.Count -gt 0){ " (filtered to: " + ($platFilter -join ',') + ")" }else{""}))

# ============================ TREND: opt-in wide monthly pull ============================
if($Trend){
  $now = Get-Date
  if(-not $CacheDir){ $cbase = if($env:LOCALAPPDATA){ $env:LOCALAPPDATA } else { $HOME }; $CacheDir = Join-Path $cbase 'swydee\ceilings' }
  New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
  $cachePath = Join-Path $CacheDir ("$reportId.json")
  $cache=@{}; if(Test-Path $cachePath){ try{ $cj=[IO.File]::ReadAllText($cachePath)|ConvertFrom-Json; foreach($p in $cj.PSObject.Properties){ $cache[$p.Name]=$p.Value } }catch{} }

  # data widgets with declared provider
  $twids=@()
  foreach($e in $s.widgets.edges){
    $n=$e.node; if($n.visual.id -in @('TEXT','PAGE_BREAK')){ continue }
    $prov=$null; $pname=$null
    if($n.source -and $n.source.parts){ $pp=@($n.source.parts | ForEach-Object { $_.provider }); if($pp.Count -gt 0){ $prov=$pp[0].id; $pname=$pp[0].name } }
    if($platFilter.Count -gt 0 -and -not (Test-ProviderMatch @($prov) $platFilter)){ continue }   # --platform filter
    $twids += @{ id=$n.id; visual=$n.visual.id; prov=$prov; pname=$pname }
  }
  # discovery: one fetch each at month/-12 (safe, dims return regardless of data rows) -> classify time widgets
  Write-Host ("trend: discovering monthly time-series widgets among {0} data widgets..." -f $twids.Count)
  $trendW=@()
  foreach($w in $twids){
    $o=Fetch-Widget $w (New-RelDateRange -12 'month') $null $script:probeOpt
    $dims=@(); try{ $dims=@($o.data.widget.dims.edges.node.name) }catch{}
    if((@($dims).Count -eq 1) -and (Test-TrendTimeWidget $dims)){ $trendW += $w; Write-Host ("  TIME {0} [{1}] prov={2} dim='{3}'" -f $w.id,$w.visual,$w.prov,($dims -join ',')) }
  }
  if($trendW.Count -eq 0){ throw "no single-month-dimension widget found; this report has no monthly time series to accumulate" }

  $curMonth = Get-CurrentMonthKey $now
  $cells=[System.Collections.ArrayList]@()
  $cov=[ordered]@{}
  $newCache=@{}
  foreach($w in $trendW){
    $ceiling=$null; $script:lastCeilingUncertain=$false; $keptStamp=$null
    $ce=$cache[$w.id]
    # probeVersion gate: a ceiling discovered by the pre-EXTR-aPatientHarvest-1 prober inferred
    # overshoot from emptiness, so it may be false. Ignore those exactly once and re-derive.
    $ceUsable = $false
    if($ce -and $null -ne $ce.probeVersion){ try { $ceUsable = ([int]$ce.probeVersion -ge 2) } catch { $ceUsable = $false } }
    if($ceUsable -and (Test-CeilingFresh $ce.discoveredAt $now 30)){
      # The revalidation caller has a safe fallback the bisect does not: an unsettled probe simply
      # means "cache not validated", so it falls through to a full probe instead of erroring.
      if(Test-CeilingStillValid (Probe-WidgetMonths $w ([int]$ce.ceilingMonths)) 2){
        $ceiling=[int]$ce.ceilingMonths
        $keptStamp=[string]$ce.discoveredAt   # a HIT must not re-stamp, or the 30-day TTL never expires
      }
    }
    if($null -eq $ceiling){ $ceiling = Get-WidgetCeiling $w }
    if($ceiling -le 0){ Write-Host ("  {0}: no monthly history (ceiling 0)" -f $w.id); continue }
    $stamp = $keptStamp
    if(-not $stamp){ $stamp = ([datetimeoffset]$now).ToString('o') }
    $newCache[$w.id]=@{ ceilingMonths=$ceiling; discoveredAt=$stamp; probeVersion=2 }
    $tfo = Fetch-Widget $w (New-RelDateRange (-1*$ceiling) 'month') $null $script:fetchOpt
    $trec = $script:lastFetchOutcome
    if($trec){ [void]$script:outcomes.Add($trec) }
    $mc = Get-TrendMonthCells $tfo $trec
    $wMonths=@()
    foreach($mo in $mc.months){
      if($mo.month -eq $curMonth){ continue }   # drop the partial current month
      $wMonths += $mo.month
      foreach($mid in @($mo.values.Keys)){
        $prov = if($w.prov){ $w.prov } else { ($mid -split ':')[0] }
        [void]$cells.Add([ordered]@{ providerId=$prov; metricId=[string]$mid; month=$mo.month; rawValue=$mo.values[$mid]; currency=$mo.currency; unit=(Unit-Of $mid) })
      }
    }
    $pk = if($w.prov){ $w.prov } else { 'unknown' }
    if(-not $cov.Contains($pk)){ $cov[$pk]=[ordered]@{ providerId=$pk; providerName=$w.pname; hasMonthlyGrain=$true; ceilingMonths=$ceiling; ceilingUncertain=[bool]$script:lastCeilingUncertain; probeLadderHit=$false; earliestMonth=$null; latestMonth=$null; windowStatus=$mc.windowStatus; probedAt=([datetimeoffset]$now).ToString('o') } }
    else {
      if($ceiling -gt $cov[$pk].ceilingMonths){ $cov[$pk].ceilingMonths=$ceiling }
      if($script:lastCeilingUncertain){ $cov[$pk].ceilingUncertain=$true }
    }
    if($wMonths.Count -gt 0){
      $mn=($wMonths|Sort-Object|Select-Object -First 1); $mx=($wMonths|Sort-Object|Select-Object -Last 1)
      if(-not $cov[$pk].earliestMonth -or $mn -lt $cov[$pk].earliestMonth){ $cov[$pk].earliestMonth=$mn }
      if(-not $cov[$pk].latestMonth   -or $mx -gt $cov[$pk].latestMonth){ $cov[$pk].latestMonth=$mx }
    }
    if($script:TrendLadder -contains $ceiling){ $cov[$pk].probeLadderHit=$true }
    Write-Host ("  {0}: ceiling {1}mo, {2} months pulled" -f $w.id,$ceiling,$wMonths.Count)
  }
  # providers present as data widgets but with no monthly grain
  foreach($p in (@($twids | ForEach-Object { $_.prov }) | Where-Object { $_ } | Sort-Object -Unique)){
    if(-not $cov.Contains($p)){ $pn=(@($twids|Where-Object{$_.prov -eq $p})[0]).pname; $cov[$p]=[ordered]@{ providerId=$p; providerName=$pn; hasMonthlyGrain=$false; ceilingMonths=0; probeLadderHit=$false; earliestMonth=$null; latestMonth=$null; windowStatus='no-monthly-widget'; probedAt=([datetimeoffset]$now).ToString('o') } }
  }

  try { [IO.File]::WriteAllText($cachePath, (($newCache | ConvertTo-Json -Depth 10)), (New-Object Text.UTF8Encoding($false))) } catch {}

  $tstamp=(Get-Date).ToString('yyyy-MM-dd-HH-mm-ss')
  $tslug=($s.name -replace '[^A-Za-z0-9]+','-').Trim('-').ToLower(); if(-not $tslug){ $tslug='report' }
  $twarn=@(); $noGrain=@($cov.Values | Where-Object { -not $_.hasMonthlyGrain } | ForEach-Object { $_.providerId })
  if($noGrain.Count -gt 0){ $twarn += ("no monthly time-series widget for provider(s): " + ($noGrain -join ', ') + " -- add a by-month widget to include them in trend history") }
  $uncertain=@($cov.Values | Where-Object { $_.ceilingUncertain } | ForEach-Object { $_.providerId })
  if($uncertain.Count -gt 0){ $twarn += ("history ceiling is a LOWER BOUND for provider(s): " + ($uncertain -join ', ') + " -- a probe window went unanswered twice, so more history may exist than was pulled") }
  $tcompleteness = Get-ExtractionCompleteness $script:outcomes $script:fetchPlan `
                     @{ maxTotalWaitSec=$MaxTotalWaitSec; totalWaitedMs=$script:totalWaitedMs; budgetExhausted=$script:budgetExhausted }
  $tdoc=[ordered]@{
    meta=[ordered]@{
      tool='Get-SwydoReport.ps1'; schemaVersion=3; trend=$true; extractedAt=(Get-Date).ToString('o')
      shareUrl=$ShareUrl; shareKey=$script:key; reportId=$reportId; clientId=$s.client.id
      trendWidgets=$trendW.Count; cellCount=$cells.Count; coverage=@($cov.Values); warnings=$twarn
      providerInventory=$providerInventory; providerFilter=$platFilter
      extractionComplete=$tcompleteness.extractionComplete; incompleteWidgets=@($tcompleteness.incompleteWidgets)
      fetchBudget=$tcompleteness.fetchBudget
    }
    report=[ordered]@{ name=$s.name; client=$s.client.name; clientId=$s.client.id; author=[ordered]@{name=$s.author.name;email=$s.author.email}; team=$s.team.name }
    trendCells=@($cells)
  }
  $tpath=Join-Path $OutDir "$tstamp-$tslug.trend.json"
  [IO.File]::WriteAllText($tpath, ($tdoc | ConvertTo-Json -Depth 100), (New-Object Text.UTF8Encoding($false)))
  try{ $script:ws.Dispose() }catch{}
  Write-Host ("trend done -> {0}  ({1} cells across {2} providers{3})" -f $tpath, $cells.Count, @($cov.Values|Where-Object{$_.hasMonthlyGrain}).Count, $(if($twarn){", "+$twarn.Count+" warning(s)"}else{""}))
  return
}

# EXTR-aUniformLattice-1 D6: when the primary is RELATIVE, our resolved STATIC window is an ASSERTION
# about Swydo's anchor and timezone. Prove it before trusting it: fetch one data widget both ways and
# compare the current value. A mismatch means our anchor disagrees with theirs, so the compare window
# we computed is wrong -- fail closed rather than ship a delta against it.
# Probe fetches (D6, D6b) must not starve or mislabel the report fetch: snapshot the shared fetch
# state here and restore it after D6b (Get-ProbeFetchSnapshot / Restore-ProbeFetchState).
$probeSnap = Get-ProbeFetchSnapshot
if($script:compareBasis -eq 'computed' -and ([string]$s.dateRange.primary.type -eq 'RELATIVE')){
  $pw = @($wids | Where-Object { $_.visual -notin @('TEXT','PAGE_BREAK') })
  if(@($pw).Count -gt 0){
    $pw0 = @($pw)[0]
    $drStatic = [pscustomobject]@{ parent=$null
      primary=[pscustomobject]@{ start=[string]$script:periodResolved.current.start; end=[string]$script:periodResolved.current.end; type='STATIC' }
      comparison=$null; baseDate=$null; timeZone=$null }
    # The same-length compare, never the unproven PREVIOUS_MONTH one: this probe tests the CURRENT
    # window, and a fetch failing on an unproven compare must not read as an anchor disagreement.
    $vSaved  = Get-ProbeCurrentValue (Fetch-Widget $pw0 $script:dr $script:sameLengthCp $script:probeOpt)
    $vStatic = Get-ProbeCurrentValue (Fetch-Widget $pw0 $drStatic $script:sameLengthCp $script:probeOpt)
    if($null -eq $vSaved -or $null -eq $vStatic -or ([string]$vSaved -ne [string]$vStatic)){
      Set-CompareBasisUntrusted   # also reverts any month-path state to the same-length window
      $warnCompare = "period NOT proven: the report's relative range and our resolved window " + [string]$script:periodResolved.current.start + ".." + [string]$script:periodResolved.current.end + " returned different values (probe widget " + [string]$pw0.id + ": '" + [string]$vSaved + "' vs '" + [string]$vStatic + "'), so our anchor disagrees with Swydo's. Comparisons are suppressed downstream."
      Write-Host ("period probe MISMATCH -> compareBasis=untrusted")
    } else {
      Write-Host ("period probe OK: relative and resolved static agree (" + [string]$vStatic + ")")
    }
  }
}

# D6b: prove PREVIOUS_MONTH before trusting it (Invoke-MonthCompareProbe). Never runs once the basis is
# 'untrusted'. Anything short of a proving witness falls back to the same-length window (still
# 'computed'), disclosed once through the D7 "comparison basis:" warning.
if($script:monthCompare -and $script:compareBasis -eq 'computed'){
  $pmS = [string]$script:periodResolved.previous.start; $pmE = [string]$script:periodResolved.previous.end
  $prevStatic = [pscustomobject]@{ parent=$null
    primary=[pscustomobject]@{ start=$pmS; end=$pmE; type='STATIC' }
    comparison=$null; baseDate=$null; timeZone=$null }
  # A VALID compare for the STATIC previous-month pull: the window adjacent to THAT pull (the D3b
  # invariant New-ComparePeriodFrom enforces). $script:sameLengthCp starts after this primary.
  $prevStaticCp = $null
  try { $prevStaticCp = New-ComparePeriodFrom (Get-PreviousWindow $pmS $pmE).start $pmS } catch { $prevStaticCp = $null }
  $probeFetch = { param($pw1,$pdr,$pcp) Fetch-Widget $pw1 $pdr $pcp $script:probeOpt }
  $mres = Invoke-MonthCompareProbe -Widgets @($wids | Where-Object { $_.visual -notin @('TEXT','PAGE_BREAK') }) `
            -Fetch $probeFetch -PrevStaticDr $prevStatic -MonthCp $script:reportCp -SameLengthCp $script:sameLengthCp `
            -PrevStaticCp $prevStaticCp -BudgetLeftMs { Get-RunBudgetLeftMs } -PerWidgetWaitMs ([int]$MaxWaitSec * 1000) -MaxWidgets 5
  if($mres.verdict -eq 'proven'){
    Write-Host ("month probe OK: previous-month compare = " + $pmS + ".." + $pmE + " (widget " + [string]$mres.widgetId + " cell " + [string]$mres.metricIndex + ")")
  } else {
    # Diagnostic detail to the console ONLY; the client-visible note is dates-only (D7 below).
    Write-Host ("month probe FAILED (" + [string]$mres.reason + ") -> same-length fallback; widget=" + [string]$mres.widgetId +
                " cell=" + [string]$mres.metricIndex + " month=" + [string]$mres.monthValue + " sameLength=" + [string]$mres.sameLengthValue +
                " static=" + [string]$mres.staticValue + " tried=" + [string]$mres.tried + " skipped=" + (@($mres.skipped) -join ','))
    Restore-SameLengthCompare
    $script:monthCompareFallback = [string]$mres.reason
  }
}
Restore-ProbeFetchState $probeSnap
# Invariant before the report fetch: an untrusted basis never carries month-path state, whichever
# path made it untrusted.
if($script:compareBasis -eq 'untrusted'){ Restore-SameLengthCompare; $script:monthCompareFallback = $null }

# 5. fetch all. The old reconcile loop is GONE: its job (wait, then ask again) now lives inside
# Fetch-Widget's verdict wait, where it is bounded and where the outcome is recorded exactly once.
# A second pass could otherwise overwrite a settled outcome and make publish depend on round timing.
$fetched=@{}; $empty=@(); $curRec=@{}
try {
  foreach($w in $wids){
    # EXTR-aUniformLattice-1: explicit compare. $null would INHERIT $script:cp (the saved spec), which
    # is the defect this unit exists to remove. When we could not build one, we fall back to the saved
    # spec because ComparePeriod! is required -- and compareBasis='untrusted' makes the analyzer
    # suppress every comparative field.
    $cpForFetch = $script:reportCp
    if($null -eq $cpForFetch){ $cpForFetch = $script:cp }
    $o = Fetch-Widget $w $null $cpForFetch $script:fetchOpt
    $fetched[$w.id]=$o
    $rec = $script:lastFetchOutcome
    if($rec){ [void]$script:outcomes.Add($rec) }
    $curRec[[string]$w.id]=$rec
    $n = Count-Edges $o
    $tag = if($n -gt 0){"DATA"} elseif($o -and $o.data.widget.content){"TEXT"} else {"none"}
    $oc = 'filled'; if($rec){ $oc = [string]$rec.outcome }
    $extra = ''
    if($oc -ne 'filled'){
      $extra = (" {0}" -f $oc)
      if($rec -and $rec.reason){ $extra = $extra + (" ({0})" -f $rec.reason) }
      if($rec -and $rec.lastVerdict){ $extra = $extra + (" verdict={0}" -f $rec.lastVerdict) }
    }
    Write-Host ("  {0,-4} {1} [{2}] rows={3}{4}" -f $tag,$w.id,$w.visual,$n,$extra)
    if($n -eq 0 -and $w.visual -notin @('TEXT','PAGE_BREAK')){ $empty += $w }
  }
  # Completeness is judged on the report fetch alone; the previous pass below reports its own gaps.
  $completeness = Get-ExtractionCompleteness $script:outcomes $script:fetchPlan `
                    @{ maxTotalWaitSec=$MaxTotalWaitSec; totalWaitedMs=$script:totalWaitedMs; budgetExhausted=$script:budgetExhausted }
  # EXTR-aPrevPass-1: the previous window as its own primary. Only when the window is proven
  # ('computed'); an untrusted basis suppresses every comparison downstream anyway.
  $fetchedPrev=@{}; $prevPassState='not-run'
  $prevPassWin=$null
  if(-not $NoPreviousPass -and $script:compareBasis -eq 'computed' -and $script:periodResolved -and $script:periodResolved.previous){
    $ppS=[string]$script:periodResolved.previous.start; $ppE=[string]$script:periodResolved.previous.end
    $prevPassWin=[ordered]@{ start=$ppS; end=$ppE }
    $ppDr=[pscustomobject]@{ parent=$null; primary=[pscustomobject]@{ start=$ppS; end=$ppE; type='STATIC' }; comparison=$null; baseDate=$null; timeZone=$null }
    $ppCp=$null; try { $ppCp = New-ComparePeriodFrom (Get-PreviousWindow $ppS $ppE).start $ppS } catch { $ppCp=$null }
    if($null -ne $ppCp){
      $prevPassState='ran'
      Write-Host ("previous-period pass: " + $ppS + ".." + $ppE)
      foreach($w in $wids){
        if($w.visual -in @('TEXT','PAGE_BREAK')){ continue }
        # Decided BEFORE the fetch, so no per-widget budget is spent on a widget the pass cannot use:
        # no breakdown / a time breakdown (silent), its own date range, or a current pull that is not whole.
        $pskip = Get-PrevPassPreSkip $fetched[$w.id] $curRec[[string]$w.id] ([string]$w.id)
        if($pskip){
          if(-not ([string]$pskip.status -eq 'skipped' -and @('no-dimensions','time-dimension') -contains [string]$pskip.reason)){ $fetchedPrev[$w.id]=$pskip }
          continue
        }
        if((Get-RunBudgetLeftMs) -lt ([int]$MaxWaitSec * 1000)){ $fetchedPrev[$w.id]='budget'; continue }
        $po = Fetch-Widget $w $ppDr $ppCp $script:fetchOpt
        $prec = $script:lastFetchOutcome
        if($prec -and ([string]$prec.outcome -notin @('filled','empty-resolved'))){ $fetchedPrev[$w.id]='incomplete' }
        elseif($prec -and [bool]$prec.truncated){ $fetchedPrev[$w.id]='incomplete' }
        else { $fetchedPrev[$w.id]=$po }
        Write-Host ("  PREV {0} rows={1}" -f $w.id,(Count-Edges $po))
      }
    } else { $prevPassState='no-compare-spec' }
  } elseif($NoPreviousPass){ $prevPassState='disabled' }
} finally { try{ $script:ws.Dispose() }catch{} }

# 6. normalize + assemble
# D1: pair each widget with ITS OWN outcome by id. Reading $script:lastFetchOutcome here would stamp
# every widget with the LAST widget's completeness -- a fabricated completeness proof.
$widgetInputs = Build-WidgetInputs $wids $fetched $script:outcomes
$widgetsOut = @(foreach($wi in $widgetInputs){ Normalize-Widget $wi.wmeta $wi.obj $wi.outcome $wi.index })
# EXTR-aPrevPass-1: merge previous-only rows + audit the comparison column. Ids and counts only.
$prevPass=[ordered]@{ state=$prevPassState; window=$prevPassWin; widgets=@(); rowsAdded=0; widgetsWithMismatch=@(); widgetsNotChecked=@() }
if($prevPassState -eq 'ran'){
  foreach($wd in $widgetsOut){
    if(-not $fetchedPrev.ContainsKey([string]$wd.id)){ continue }
    $pobj=$fetchedPrev[[string]$wd.id]
    if($pobj -is [string]){ $mr=New-PrevPassResult ([string]$wd.id); $mr.status='incomplete'; $mr.reason=$pobj }
    elseif($pobj -is [System.Collections.Specialized.OrderedDictionary]){ $mr=$pobj }   # Get-PrevPassPreSkip record
    else { $mr = Merge-PreviousPeriodRows $wd $pobj }
    Add-PrevPassResult $prevPass $mr
    if([int]$mr.rowsAdded -gt 0){ Write-Host ("  previous-only rows added: {0} -> {1}" -f $wd.id,$mr.rowsAdded) }
  }
}

# S14/D9: opt-in only. Runs after the fetch loop, so a probe error cannot disturb a live data socket.
$fieldProbe = $null
if($ProbeFields){
  try {
    $probeW = @($widgetsOut | Where-Object { $_.kind -eq 'data' })
    if(@($probeW).Count -gt 0){
      $pid0 = [string]@($probeW)[0].id
      Write-Host ("field probe: {0} candidate(s) against widget {1}" -f @(Get-FieldProbeCandidates).Count, $pid0)
      $fp = Invoke-FieldProbe $pid0 $script:dr $script:cp
      $bk = Get-BlobKeyProbe $fetched[$pid0]
      if($bk){ $fp += ,$bk }
      $fieldProbe = @($fp)
      foreach($r in $fieldProbe){ Write-Host ("  {0,-28} present={1}" -f $r.field, $r.present) }
    }
  } catch { Write-Host ("field probe skipped: " + $_.Exception.Message) }
}
$warnings=@(); if($empty.Count -gt 0){ $warnings += ("no rows returned for: " + (($empty|ForEach-Object{$_.id}) -join ', ')) }
$unitBasis = @('google-adwords','facebook-ads')
$provIds = @(); foreach($wd in $widgetsOut){ if($wd.kind -eq 'data' -and $wd.metrics){ foreach($m in $wd.metrics){ $provIds += (($m.id -split ':')[0]) } } }
$provIds = @($provIds | Sort-Object -Unique)
# EXTR-aUniformLattice-1 D7: disclose when the report's own compare setting is not the window we used.
# Client-READABLE: this becomes a force-surfaced GAP_WARNINGS finding, so it names the windows in plain
# language (Get-CompareBasisWarning). A month-compare fallback is folded into the SAME warning, so the
# fallback produces one "comparison basis:" note, not two.
if($warnCompare){ $warnings += $warnCompare }
else {
  $cbw = Get-CompareBasisWarning $script:periodResolved $s.compareDateRange $script:reportCp ([bool]$script:monthCompareFallback)
  if($cbw){ $warnings += $cbw }
}
# EXTR-aPrevPass-1: client-readable limits, dates only (these become force-surfaced GAP_WARNINGS).
if($prevPassState -eq 'ran' -and $prevPassWin){
  $pwTxt = [string]$prevPassWin.start + ' to ' + [string]$prevPassWin.end
  if(@($prevPass.widgetsNotChecked).Count -gt 0){
    $warnings += ("previous-period check incomplete: " + @($prevPass.widgetsNotChecked).Count + " breakdown(s) could not be fully checked for " + $pwTxt + ", so rows that existed only in that period may be missing from them.")
  }
  if(@($prevPass.widgetsWithMismatch).Count -gt 0){
    $warnings += ("previous-period check: " + @($prevPass.widgetsWithMismatch).Count + " breakdown(s) returned different " + $pwTxt + " values when that period was pulled on its own than in the comparison column, so treat their comparisons with care.")
  }
}
$unverified = @($provIds | Where-Object { $_ -notin $unitBasis })
if($unverified.Count -gt 0){ $warnings += ("units not inferred for unverified provider(s): " + ($unverified -join ', ') + " -- values are raw; confirm scale/currency downstream") }

$doc = [ordered]@{
  meta = [ordered]@{
    tool='Get-SwydoReport.ps1'; schemaVersion=3; extractedAt=(Get-Date).ToString('o')
    shareUrl=$ShareUrl; shareKey=$script:key; reportId=$reportId; clientId=$s.client.id
    widgetCount=$wids.Count; dataWidgets=@($widgetsOut|Where-Object{$_.kind -eq 'data'}).Count
    unitBasis=$unitBasis; warnings=$warnings; providerInventory=$providerInventory; providerFilter=$platFilter
    periodResolved=$script:periodResolved; compareBasis=$script:compareBasis; savedComparePeriod=$s.compareDateRange
    extractionComplete=$completeness.extractionComplete; incompleteWidgets=@($completeness.incompleteWidgets)
    fetchBudget=$completeness.fetchBudget
  }
  report = [ordered]@{
    name=$s.name; subtitle=$s.subtitle; orientation=$s.orientation
    client=$s.client.name; clientId=$s.client.id; author=[ordered]@{name=$s.author.name;email=$s.author.email}; team=$s.team.name
    dateRange=$s.dateRange; compareDateRange=$s.compareDateRange; dateRangeResolved=$script:drResolved
    sections=@($s.sections|ForEach-Object{ [ordered]@{id=$_.id;name=$_.name} }); custom=$s.custom
  }
  widgets = $widgetsOut
}
# S14: additive and last, so meta's existing key order is byte-stable when the probe is off.
if($null -ne $fieldProbe){ $doc.meta.fieldProbe=@($fieldProbe) }
$doc.meta.previousPass = $prevPass
# EXTR-aPrevPass-1: additive. report.dateRange is the range the data was pulled for; when -Period pinned
# it, the dashboard's own saved range survives only here.
$doc.meta.periodPinned = [bool]$script:periodPin
$doc.meta.pinnedPeriod = $(if($script:periodPin){ [string]$script:periodPin.period } else { $null })
$doc.meta.savedDateRange = $savedDateRange

$stamp = (Get-Date).ToString('yyyy-MM-dd-HH-mm-ss')
$slug  = ($s.name -replace '[^A-Za-z0-9]+','-').Trim('-').ToLower(); if(-not $slug){ $slug='report' }
$path  = Join-Path $OutDir "$stamp-$slug.json"
[IO.File]::WriteAllText($path, ($doc | ConvertTo-Json -Depth 100), (New-Object Text.UTF8Encoding($false)))
Write-Host ("done -> {0}  ({1} widgets, {2} with data{3})" -f $path, $wids.Count, $doc.meta.dataWidgets, $(if($warnings){", "+$warnings.Count+" warning(s)"}else{""}))
