<#
.SYNOPSIS
  Deterministically verify a /swydee client report against its facts file:
  every measure number traces to a facts display string, comparison claims are
  backed by comparison data, required findings/caveats are surfaced, no credential leaks.

.DESCRIPTION
  The mechanized half of "the numbers check out". No model judgment here - a pure
  offline tracer (PS 5.1 / .NET only). Functions-first; dot-source with -DefineOnly for
  unit tests. Reads nothing but the two inputs; writes nothing; exits 1 on any violation.

  Checks (per reconciled UNIT_closer_spec review outcome + post-build code review):
   1 tracing        - every measure token matches a same-TYPE fact display string within
                      display tolerance (half the coarser ULP), scoped to the section's
                      platform. Finding numbers are in scope only for the paragraph echoing
                      that finding's fid. Ambiguous (>1) or unknown platform anchors are flagged.
   2 comparison     - a comparative claim on a value whose only candidates are
                      hasComparison=false is flagged.
   3 surfacing      - every finding sev>=major OR requiresDownstreamData must echo its fid
                      as <!-- finding:<fid> -->; every comparisonCaveat must appear (object
                      caveats via <!-- caveat:<id> -->); a surfaced requiresDownstreamData
                      finding needs a downstream clause.
   4 hygiene        - the report must contain no share-key credential pattern (case-insensitive).
   + estimates      - modeled estimates (facts.estimates) trace only on their anchored, labelled lines
                      inside "Estimates (modeled)"; the rules are in _EstimateCheck.ps1.
   + headings       - heading text is traced in its section's scope (the title and Recommendations
                      headings excepted); a comment spanning lines is `multiline-comment`.
                      Rules in _CloserGaps.ps1.

.PARAMETER Report   Path to the generated report .md
.PARAMETER Facts    Path to the *.facts.json produced by Analyze-SwydoReport.ps1
.PARAMETER TraceRecommendations  Also trace numbers inside "## Recommendations" (default: skip -
                    recommendations carry proposed targets/thresholds that are not facts).
.PARAMETER DefineOnly  Define functions and exit (for unit tests). No file I/O, no exit code.
#>
param(
  [string]$Report,
  [string]$Facts,
  [string]$PublishTo,          # on PASS, write a client copy with the machine anchors stripped
  [switch]$TraceRecommendations,
  [switch]$DefineOnly
)
$ErrorActionPreference = 'Stop'

# ---- constants (ASCII source; currency symbols via [char] to survive PS 5.1 decoding) ----
$script:CurClass = '[\$' + [char]0x20AC + [char]0xA3 + ']'          # $ EUR GBP
$script:DashRx  = '[' + [char]0x2212 + [char]0x2013 + [char]0x2014 + ']'   # minus / en / em dash
$script:TildeRx = '[~' + [char]0x2248 + ']'                                # ~ / approx
# A leading +/- is a sign ONLY at a sign position (start / after space or "(") - never when it is a
# word-joiner or range hyphen ("Ad Group-3.75", "$500-$600", "5%-10%").
$script:SignRx = '(?:(?<![\w.,$%)-])[+-])?'
# A bare number must not be glued to a preceding word/identifier (labels: "Group-3.75", "Q3", "v1.5",
# "ID12345"). The first lookbehind rejects a preceding letter OR digit so a match cannot start in the
# middle of a letter-led alphanumeric run (which would leak/truncate a phantom tail like ID12345 -> 2345).
$script:LabelGuard = '(?<![A-Za-z0-9])(?<![A-Za-z][-_/.])'
# Master token regex - ordered alternation, exempt shapes first so dates/"25-34"/"3x"/"2026" win.
$script:TokRx = '(?<mult>\d+(?:\.\d+)?\s*[xX])' +
                '|(?<date>(?<![\d-])(?:19|20)\d\d-\d{1,2}(?:-\d{1,2})?(?![\d-]))' +
                '|(?<range>\d+\s*-\s*\d+)' +
                '|(?<bucket>\d+\+)' +
                '|(?<cur>' + $script:SignRx + $script:CurClass + '\s?\d[\d,]*(?:\.\d+)?\s*[KMB]?)' +
                '|(?<pct>' + $script:SignRx + '\d[\d,]*(?:\.\d+)?\s*%)' +
                '|(?<year>20\d\d)' +
                '|(?<bare>' + $script:LabelGuard + $script:SignRx + '\d[\d,]*(?:\.\d+)?\s*[KMB]?)'
# Comparative verbs (conservative - excludes idiomatic bare up/down to avoid false positives).
$script:CmpRx = '(?i)\b(grew|grow|grown|growth|fell|fall|fallen|rose|rise|risen|declin\w*|' +
                'increas\w*|decreas\w*|higher|lower|improv\w*|worse|worsen\w*|dropp?\w*|' +
                'climb\w*|surg\w*|plung\w*|gained?|lost|vs\.?|year-over-year|' +
                'quarter-over-quarter|QoQ|YoY|compared)\b'
# Credential leak patterns (fail-closed; case-insensitive so SWY.DO/... can't slip through).
$script:CredRx = '(?i)swy\.do/shares/[A-Za-z0-9_-]+|/g/[A-Za-z0-9_-]+/reports/'
# Downstream / lead-quality clause (for requiresDownstreamData findings).
$script:DownRx = '(?i)(downstream|lead[- ]quality|lead quality|conversion quality|' +
                 'qualit\w* of (the )?leads|confirm\w*.{0,40}(sales|crm|close|revenue))'

function Normalize-Num($s){
  # -> [double] (K/M/B expanded, symbols/commas/percent/plus stripped), or $null.
  if($null -eq $s){ return $null }
  $t = ([string]$s).Trim()
  $t = $t -replace $script:DashRx,'-'
  $t = $t -replace '(?i)^\s*(about|approx\.?|around|nearly|almost)\s+',''
  $t = $t -replace $script:TildeRx,''
  $mult = 1.0
  $m = [regex]::Match($t,'(?i)([kmb])\s*$')
  if($m.Success){
    switch($m.Groups[1].Value.ToUpper()){ 'K'{$mult=1e3} 'M'{$mult=1e6} 'B'{$mult=1e9} }
    $t = $t.Substring(0,$m.Index)
  }
  $neg = ($t -match '^[^\d]*-')                        # a '-' before the first digit (incl. "$-2,500")
  $core = $t -replace '[^0-9\.]',''                   # digits + dot only
  if($core -eq '' -or $core -eq '.'){ return $null }
  $d = 0.0
  if([double]::TryParse($core,[ref]$d)){
    if($neg){ $d = -$d }
    return [double]($d * $mult)
  }
  return $null
}

function Type-FromDisplay($s){
  if($null -eq $s){ return 'number' }
  $t = [string]$s
  if($t -match $script:CurClass){ return 'currency' }
  if($t -match '%'){ return 'percent' }
  return 'number'
}

function Map-CellType($t){
  # Facts breakdown cells carry an authoritative type (currency|percent|count|ratio|number).
  # Collapse to the tracer's 3 comparable types. Preferred over inferring from the display string.
  switch -Regex ([string]$t){ '^(?i)currency$' { 'currency' } '^(?i)percent$' { 'percent' } default { 'number' } }
}

function Get-Ulp($disp){
  # Smallest represented step of a display string = 10^(-decimals) * (K/M/B multiplier).
  # Used for tolerance: a display rounds the true value by at most half its ULP.
  if($null -eq $disp){ return 1.0 }
  $t = ([string]$disp).Trim() -replace $script:DashRx,'-'
  $mult = 1.0
  $m = [regex]::Match($t,'(?i)([kmb])\s*$')
  if($m.Success){ switch($m.Groups[1].Value.ToUpper()){ 'K'{$mult=1e3} 'M'{$mult=1e6} 'B'{$mult=1e9} }; $t = $t.Substring(0,$m.Index) }
  $dec = 0
  $dm = [regex]::Match($t,'\.(\d+)')
  if($dm.Success){ $dec = $dm.Groups[1].Value.Length }
  return [double]([math]::Pow(10,-$dec) * $mult)
}

function Get-MeasureTokens($text){
  # Returns [ordered]@{ raw; value; type; index; signed } for MEASURE tokens only.
  # Exempts years, quarters, buckets (\d+\+), ranges (25-34), multipliers (3x),
  # and small bare integers (<100, no comma/decimal).
  $out = New-Object System.Collections.ArrayList
  if($null -eq $text){ return $out }
  $norm = ([string]$text) -replace $script:DashRx,'-'
  foreach($mm in [regex]::Matches($norm,$script:TokRx)){
    $g = $mm.Groups
    if($g['year'].Success -or $g['date'].Success){ continue }   # calendar years and ISO date labels
    $end = $mm.Index + $mm.Length
    if($g['mult'].Success -or $g['range'].Success -or $g['bucket'].Success){
      # buckets/ranges/multipliers are demographic/ROAS shapes and are exempt ONLY when small
      # (65+, 25-34, 3x). A large "40000+" / "25000-30000" / "12500x" is a measure smuggled past the
      # tokenizer by trivial phrasing - fall through and require EVERY number in it to trace.
      $enums = @([regex]::Matches($mm.Value,'\d[\d,]*(?:\.\d+)?') | ForEach-Object { Normalize-Num $_.Value })
      $emax = ($enums | Measure-Object -Maximum).Maximum
      # a range/bucket whose numbers are all year-like (1900-2099) is a year range, not a smuggled count
      $allYears = ($enums.Count -gt 0) -and (@($enums | Where-Object { $_ -lt 1900 -or $_ -gt 2099 }).Count -eq 0)
      if($null -eq $emax -or $emax -lt 1000 -or $allYears){ continue }
      foreach($e in $enums){ if($null -ne $e){ [void]$out.Add([ordered]@{ raw=$mm.Value.Trim(); value=$e; type='number'; index=$mm.Index; end=$end; signed=$false }) } }
      continue
    }
    $raw = $mm.Value.Trim()
    $type = 'number'; $isMeasure = $false
    if($g['cur'].Success){ $type='currency'; $isMeasure=$true }
    elseif($g['pct'].Success){ $type='percent'; $isMeasure=$true }
    elseif($g['bare'].Success){
      $type='number'
      $hasSep = ($raw -match ',') -or ($raw -match '\.') -or ($raw -match '(?i)[kmb]$')
      $val0 = Normalize-Num $raw
      # list-size / lookback context integers ("top 100", "first 200", "past 90 days") are not measures.
      # \b anchors the word so "Desktop 987654" / "homepage 500" are NOT exempted; and only small values
      # are exempted (a large "last 45000" is a measure that must trace).
      $pre = if($mm.Index -gt 0){ $norm.Substring([math]::Max(0,$mm.Index-8), [math]::Min(8,$mm.Index)) } else { '' }
      $isContext = ($pre -match '(?i)\b(top|first|last|next|past|page)\s*$')
      if(-not $hasSep -and $isContext -and ($null -eq $val0 -or [math]::Abs($val0) -lt 1000)){ $isMeasure=$false }
      elseif($hasSep -or ($null -ne $val0 -and [math]::Abs($val0) -ge 100)){ $isMeasure=$true }
    }
    if(-not $isMeasure){ continue }
    $v = Normalize-Num $raw
    if($null -eq $v){ continue }
    [void]$out.Add([ordered]@{ raw=$raw; value=$v; type=$type; index=$mm.Index; end=$end; signed=($raw -match '^[+-]') })
  }
  return $out
}

function Add-Candidate($list,$disp,$hasCmp,$explicitType){
  # $explicitType (from the fact cell's own type field) is authoritative; fall back to the display
  # string only when the fact carries no type (kills e.g. a symbol-less currency reading as a count).
  $v = Normalize-Num $disp
  if($null -eq $v){ return }
  if($explicitType){ $ty = Map-CellType $explicitType } else { $ty = Type-FromDisplay $disp }
  [void]$list.Add([ordered]@{ value=$v; type=$ty; hasComparison=[bool]$hasCmp; ulp=(Get-Ulp $disp) })
}

function Add-StringNumbers($list,$str){
  # Numbers pulled from a finding's statement/evidence prose. hasComparison=$true (never trips the
  # comparison guard - these are computed facts, and the guard is for headline/breakdown cells).
  # Share-type numbers are the exception: Add-FindingNumbers routes them through Add-ShareNumber.
  foreach($t in @(Get-MeasureTokens $str)){
    [void]$list.Add([ordered]@{ value=$t.value; type=$t.type; hasComparison=$true; ulp=(Get-Ulp $t.raw) })
  }
}
# ---- share-type finding numbers are NOT comparative --------------------------------------------
# A share ("84% of the previous period's Conversions", "is 70% of Conversions") is a part-of-a-total,
# not a change between periods. Indexed as hasComparison=$true it could back "Conversions dropped 84%".
# Shares still TRACE; they just cannot satisfy a comparison claim.
#  - evidence keys named like a share (share, previousShare, effortShare, resultShare, ...). Fail
#    closed: any future key ending in "share" is a share too, except the listed keys that hold a
#    MEASURED metric value whose own period comparison lives in the headline.
#  - statement percents equal to one of the finding's share values (its share evidence, or its
#    scope.sharePct, the "within a 3% subset" clause), unless a non-share evidence value of the same
#    finding has that value too (a delta that happens to equal a share keeps its comparison).
#  - every percent in the statement of a rule whose statement percents are all shares.
$script:ShareKeyRx = '(?i)share$'
$script:ShareKeyMeasured = @('impressionShare')                 # ANOM_BUDGET_CONSTRAINED: the Search impression share metric
$script:ShareOnlyPctRules = @('ANOM_PREVIOUS_ONLY')              # its percents: row share of the previous total, scope subset
function Test-ShareEvidenceKey($key){
  $k = [string]$key
  if($script:ShareKeyMeasured -contains $k){ return $false }
  return ($k -match $script:ShareKeyRx)
}
function Add-ShareNumber($list,$tok){
  [void]$list.Add([ordered]@{ value=$tok.value; type=$tok.type; hasComparison=$false; share=$true; ulp=(Get-Ulp $tok.raw) })
}
function Test-NumIn($v,$vals){ foreach($x in @($vals)){ if($null -ne $x -and [math]::Abs([double]$x - [double]$v) -lt 1e-9){ return $true } }; return $false }
function Add-FindingNumbers($list,$f){
  # Same candidates, same order as before (statement first, then each evidence value); only the
  # share-type ones are indexed with hasComparison=$false.
  $shareVals = New-Object System.Collections.ArrayList
  $otherVals = New-Object System.Collections.ArrayList
  $evKeys = @()
  if($f.evidence){ $evKeys = @($f.evidence.PSObject.Properties.Name) }
  foreach($ek in $evKeys){
    $isShareKey = Test-ShareEvidenceKey $ek
    foreach($t in @(Get-MeasureTokens ([string]$f.evidence.$ek))){
      if($t.type -ne 'percent'){ continue }
      if($isShareKey){ [void]$shareVals.Add($t.value) } else { [void]$otherVals.Add($t.value) }
    }
  }
  if($f.scope -and ($f.scope.PSObject.Properties.Name -contains 'sharePct') -and $null -ne $f.scope.sharePct){
    $sp = $null; try { $sp = [double]$f.scope.sharePct } catch { $sp = $null }
    if($null -ne $sp){ [void]$shareVals.Add($sp) }
  }
  $allPctShare = ($script:ShareOnlyPctRules -contains [string]$f.ruleId)
  foreach($t in @(Get-MeasureTokens ([string]$f.statement))){
    $isShare = $false
    if($t.type -eq 'percent'){
      if($allPctShare){ $isShare = $true }
      elseif((Test-NumIn $t.value $shareVals) -and -not (Test-NumIn $t.value $otherVals)){ $isShare = $true }
    }
    if($isShare){ Add-ShareNumber $list $t }
    else { [void]$list.Add([ordered]@{ value=$t.value; type=$t.type; hasComparison=$true; ulp=(Get-Ulp $t.raw) }) }
  }
  foreach($ek in $evKeys){
    if(Test-ShareEvidenceKey $ek){ foreach($t in @(Get-MeasureTokens ([string]$f.evidence.$ek))){ Add-ShareNumber $list $t } }
    else { Add-StringNumbers $list ([string]$f.evidence.$ek) }
  }
}
function Add-AnnotationNumbers($list,$str){
  # Numbers in an owner annotation (U3): the account owner's internal notes, used by the analyst and
  # never quoted to the client. hasComparison=$false ON PURPOSE: a note number must trace like any
  # figure BUT must NOT satisfy a comparison claim, so a "grew to 45,000" taken from a note trips the
  # comparison guard (enforced in the comparison check below, which no longer exempts $h.ann).
  foreach($t in @(Get-MeasureTokens $str)){
    [void]$list.Add([ordered]@{ value=$t.value; type=$t.type; hasComparison=$false; ann=$true; ulp=(Get-Ulp $t.raw) })
  }
}

function Build-FactIndex($facts){
  # -> @{ global; byPlatform=@{id->[..]}; nameToId; byFid=@{fid->[..]} }
  # global/byPlatform hold ONLY measured display strings (headline/breakdown/timeSeries).
  # Finding statement/evidence numbers go into byFid ONLY - they are in scope for a report
  # paragraph solely when that paragraph echoes the finding's fid, never platform-wide/global.
  # (Otherwise every number in model-authored finding prose becomes a fabrication haystack.)
  $global   = New-Object System.Collections.ArrayList
  $byPlat   = @{}
  $nameToId = @{}
  $byFid    = @{}
  $byAnn    = @{}
  foreach($p in @($facts.platforms)){
    $plid = [string]$p.id
    $plist = New-Object System.Collections.ArrayList
    $byPlat[$plid] = $plist
    if($p.name){ $nameToId[[string]$p.name] = $plid }
    # headline (delta is always a percent; current/previous carry the metric's type when present)
    if($p.headline){
      foreach($hk in $p.headline.PSObject.Properties.Name){
        $h = $p.headline.$hk
        Add-Candidate $plist $h.displayCurrent  $h.hasComparison $h.type
        Add-Candidate $plist $h.displayPrevious $h.hasComparison $h.type
        Add-Candidate $plist $h.displayDelta    $true            'percent'
      }
    }
    # breakdown rows (cells carry an authoritative type)
    foreach($bd in @($p.breakdowns)){
      foreach($row in @($bd.rows)){
        if(-not $row.values){ continue }
        foreach($mn in $row.values.PSObject.Properties.Name){
          $cell = $row.values.$mn
          Add-Candidate $plist $cell.display $cell.hasComparison $cell.type
          if($cell.PSObject.Properties.Name -contains 'displayPrevious'){ Add-Candidate $plist $cell.displayPrevious $cell.hasComparison $cell.type }
          if($cell.PSObject.Properties.Name -contains 'delta'){ Add-Candidate $plist $cell.delta $true 'percent' }
        }
      }
    }
    # time series (derived CPL/cost-per-conv are money; pacing series inherits its display; netChange is %)
    foreach($ts in @($p.timeSeries)){
      foreach($b in @($ts.buckets)){
        if($b.derived){ foreach($dn in $b.derived.PSObject.Properties.Name){ Add-Candidate $plist $b.derived.$dn $false 'currency' } }
      }
      if($ts.pacing){
        foreach($sp in @($ts.pacing.series)){ Add-Candidate $plist $sp.display $false $null }
        if($ts.pacing.PSObject.Properties.Name -contains 'netChange'){ Add-Candidate $plist $ts.pacing.netChange $true 'percent' }
      }
    }
    foreach($c in $plist){ [void]$global.Add($c) }
  }
  # findings -> byFid only
  if($facts.findings){
    foreach($cat in @('wins','losses','anomalies','discrepancies','dataGaps')){
      foreach($f in @($facts.findings.$cat)){
        $fid = [string]$f.fid
        if(-not $fid){ continue }
        if(-not $byFid.ContainsKey($fid)){ $byFid[$fid] = New-Object System.Collections.ArrayList }
        Add-FindingNumbers $byFid[$fid] $f
      }
    }
  }
  # annotations (U3) -> byAnnotation only; in scope solely on a line echoing <!-- annotation:aid -->
  if($facts.meta -and $facts.meta.annotations){
    foreach($a in @($facts.meta.annotations)){
      $aid = [string]$a.aid
      if(-not $aid){ continue }
      if(-not $byAnn.ContainsKey($aid)){ $byAnn[$aid] = New-Object System.Collections.ArrayList }
      Add-AnnotationNumbers $byAnn[$aid] ([string]$a.text)
    }
  }
  return @{ global=$global; byPlatform=$byPlat; nameToId=$nameToId; byFid=$byFid; byAnnotation=$byAnn }
}

function Find-Candidates($tok,$cands){
  # match = same TYPE and value within tolerance = half the REPORT TOKEN's ULP. Keying tolerance to
  # the token (not the coarser of the two) means a report stating more precision than a coarse fact
  # ("1,249,000" vs "1.2M") must round TO the fact and is otherwise flagged, while a coarse report
  # token ("1.2M") still matches a precise fact within its own coarse step, and off-by-one on
  # equal-precision integers (432 vs 433) is caught.
  # Explicitly-signed tokens (+/-x%) must match on SIGNED value - a "+12.5%" claim cannot trace a
  # -12.5% fact; unsigned tokens match on magnitude (prose "down 12.5%" legitimately drops the sign).
  $hits = New-Object System.Collections.ArrayList
  $tol = [math]::Max(0.5 * (Get-Ulp $tok.raw), 0.001)
  foreach($c in $cands){
    if($c.type -ne $tok.type){ continue }
    if($tok.signed){ $d = [math]::Abs([double]$tok.value - [double]$c.value) }
    else { $d = [math]::Abs([math]::Abs([double]$tok.value) - [math]::Abs([double]$c.value)) }
    if($d -le $tol){ [void]$hits.Add($c) }
  }
  return $hits
}

function Split-Sections($reportText){
  # -> list of @{ header; kind(platform|recommendations|general); platformId; platformIdCount; level; text; isTitle }
  #
  # TITLE: the first heading of the document, and only when it is level 1. It is the only heading
  # exempt from heading tracing for being a title, and it never opens a Recommendations section.
  # RECOMMENDATIONS: opened by any heading other than the title whose VISIBLE text (comments removed)
  # starts with "Recommendation(s)" - leading numbering/punctuation allowed ("## 5. Recommendations and
  # next steps"). It runs to the next heading of the same or a higher level, and every sub-section
  # inside it is kind 'recommendations' too. "## Recommended bid strategy", "## Google Ads
  # recommendations" and a hidden <!-- recommend --> do NOT open one: their numbers are traced.
  $sections = New-Object System.Collections.ArrayList
  $lines = ((([string]$reportText) -replace "`r`n","`n") -replace "`r","`n") -split "`n"
  $cur = [ordered]@{ header='(intro)'; level=0; lines=(New-Object System.Collections.ArrayList) }
  function _finalize($s){
    $txt = ($s.lines -join "`n")
    # search the header line too, so '## Google Ads <!-- platform:google_ads -->' is not silently dropped
    $hay = [string]$s.header + "`n" + $txt
    $secpids = @(); foreach($pm in [regex]::Matches($hay,'<!--\s*platform:([^\s]+?)\s*-->')){ $secpids += $pm.Groups[1].Value }
    $secpid = if($secpids.Count -gt 0){ $secpids[0] } else { $null }
    $kind = 'general'
    if($secpid){ $kind='platform' }
    return [ordered]@{ header=$s.header; kind=$kind; platformId=$secpid; platformIdCount=$secpids.Count; level=$s.level; text=$txt; isTitle=$false }
  }
  foreach($ln in $lines){
    $hm = [regex]::Match($ln,'^(#{1,6})\s+(.*)$')
    if($hm.Success){
      [void]$sections.Add((_finalize $cur))
      $cur = [ordered]@{ header=$hm.Groups[2].Value.Trim(); level=$hm.Groups[1].Value.Length; lines=(New-Object System.Collections.ArrayList) }
    } else {
      [void]$cur.lines.Add($ln)
    }
  }
  [void]$sections.Add((_finalize $cur))
  $recLevel = 0; $seenHeading = $false
  foreach($x in $sections){
    if([int]$x.level -lt 1){ continue }
    if(-not $seenHeading){ $seenHeading = $true; if([int]$x.level -eq 1){ $x.isTitle = $true } }
    if($recLevel -gt 0 -and [int]$x.level -le $recLevel){ $recLevel = 0 }
    $visibleHeader = ([string]$x.header) -replace '<!--.*?-->',''
    if(-not $x.isTitle -and $visibleHeader -match '(?i)^[^A-Za-z]*recommendations?\b'){ $recLevel = [int]$x.level }
    if($recLevel -gt 0){ $x.kind = 'recommendations' }
  }
  return $sections
}

# ===================== derived metrics (Resolve-SwydoMetric.ps1) =====================
# facts.derivedMetrics.entries[] are figures the PLATFORM DOES NOT REPORT: a tool computed them from
# reported components. They trace ONLY on a body line of their own platform's section that echoes
# <!-- derived:<id> -->, and that line must say so in text the client still sees after the anchors are
# stripped. Everything here is inert when the facts carry no derivedMetrics block and the report no
# derived anchor, so every pre-existing facts file verifies exactly as before.
#
# Trust rule: the model writes the REQUEST as well as the report, so nothing the request can spell
# (label, source, and the refusal reasons that echo request text) is ever a tracing candidate. Only
# tool-computed displays, facts values, the tool's own notes and the facts-built formula are.
$script:DerAnchorRx   = '<!--\s*derived:([^\s]+?)\s*-->'
$script:DerMinVersion = 2      # v1 entries could rest on a request-asserted widget total
$script:DerApos       = "['" + [char]0x2019 + "]"
# the approximation word must sit DIRECTLY before the figure ("about $42.26"), optionally with a bracket
$script:DerApproxEndRx = '(?i)(?:\b(?:about|approximately|approx\.?|roughly|around|circa|nearly|almost)\s+|[~' + [char]0x2248 + ']\s?)[(\[]?$'
$script:DerRefuseRx   = '(?i)\b(could not|cannot|can' + $script:DerApos + 't|couldn' + $script:DerApos + 't|unable to)\b.{0,40}\b(calculat\w*|deriv\w*|comput\w*|work(ed)? out)\b'

function Get-DerivedMarkRx($platformName){
  # The ONE accepted family of wording, as a closed grammar: a derived word (not itself negated),
  # immediately followed by a statement that the platform does not report the figure:
  #   derived - not a figure <P> reports | calculated, not reported by <P> | computed: <P> does not / doesn't report it
  # <P> is the entry's platform name, "the platform" or "the dashboard".
  $p = '(?:' + $(if($platformName){ [regex]::Escape([string]$platformName) + '|' } else { '' }) + 'the platform|the dashboard)'
  $neg = '(?<!(?:\bnot|\bnever|n' + $script:DerApos + 't)\s+(?:\w+\s+){0,2})'
  $sep = '\s*[,;:(' + [char]0x2014 + [char]0x2013 + '-]?\s*'
  $tail = '(?:not\s+a\s+(?:figure|number|metric)\s+(?:that\s+)?' + $p + '\s+reports' +
          '|not\s+reported\s+by\s+' + $p +
          '|' + $p + '\s+(?:does\s+not|doesn' + $script:DerApos + 't)\s+report\s+(?:it|this(?:\s+(?:figure|number|metric))?))'
  return ('(?i)' + $neg + '\b(?:derived|calculated|computed)\b' + $sep + $tail)
}
function Add-DerivedCandidate($list,$disp,$hasCmp,$type,$flags){
  # $flags: der (entry id), fig (a figure of the entry itself), approx (needs approximate wording),
  #         bound (an end of the range), neg (a negative VALUE, so its minus sign is not a comparison)
  $v = Normalize-Num $disp
  if($null -eq $v){ return }
  if($type){ $ty = Map-CellType $type } else { $ty = Type-FromDisplay $disp }
  $c = [ordered]@{ value=$v; type=$ty; hasComparison=[bool]$hasCmp; ulp=(Get-Ulp $disp); der=$null; fig=$false; approx=$false; bound=$false; neg=$false }
  if($flags){ foreach($k in $flags.Keys){ $c[$k] = $flags[$k] } }
  [void]$list.Add($c)
}
function Build-DerivedIndex($facts){
  # -> @{ id -> @{ entry; resolved; stale; cands; ranges; markRx; seen; formulaSeen } }
  $idx = @{}
  if(-not $facts -or -not ($facts.PSObject.Properties.Name -contains 'derivedMetrics') -or -not $facts.derivedMetrics){ return $idx }
  foreach($e in @($facts.derivedMetrics.entries)){
    $id = [string]$e.id
    if(-not $id){ continue }
    $cands = New-Object System.Collections.ArrayList
    $ranges = New-Object System.Collections.ArrayList
    $resolved = ([string]$e.status -eq 'resolved')
    # an entry from an older tool version, or one resting on a request-asserted widget, lends nothing
    $stale = (-not ($e.PSObject.Properties.Name -contains 'v')) -or ([int]$e.v -lt $script:DerMinVersion)
    foreach($pn in @('current','previous')){ if($e.$pn){ foreach($in in @($e.$pn.inputs)){ if($in -and $in.source -and ([string]$in.source.basis -eq 'request-asserted')){ $stale = $true } } } }
    if($resolved -and -not $stale){
      $hasCmp = [bool]($e.comparison -and $e.comparison.hasComparison -eq $true)
      foreach($pn in @('current','previous')){
        $pb = $e.$pn
        if(-not $pb -or -not ($pb.PSObject.Properties.Name -contains 'display')){ continue }
        $isNeg = ((Normalize-Num $pb.display) -lt 0)
        Add-DerivedCandidate $cands $pb.display     $hasCmp $e.type @{ der=$id; fig=$true; approx=($pb.approximate -eq $true); neg=$isNeg }
        Add-DerivedCandidate $cands $pb.displayLow  $hasCmp $e.type @{ der=$id; fig=$true; bound=$true }
        Add-DerivedCandidate $cands $pb.displayHigh $hasCmp $e.type @{ der=$id; fig=$true; bound=$true }
        if($pb.displayLow -and $pb.displayHigh){ [void]$ranges.Add(@([string]$pb.displayLow,[string]$pb.displayHigh)) }
        foreach($in in @($pb.inputs)){
          if(-not $in){ continue }
          # inputs and their rows are facts or subtotals, never comparison evidence: a comparison claim
          # on a headline input still passes through the platform's own pool, with the headline's own flag
          $sub = [bool]($in.source -and [string]$in.source.kind -ne 'headline')
          Add-DerivedCandidate $cands $in.display $false $in.type @{ der=$id; fig=$sub }
          if($in.source){
            foreach($r in (@($in.source.rows) + @($in.source.otherRows))){ if($r){ Add-DerivedCandidate $cands $r.display $false $in.type @{ der=$id } } }
            foreach($cb in @($in.source.corroboratedBy)){ if($cb){ Add-DerivedCandidate $cands $cb.display $false $in.type @{ der=$id } } }
            if($in.source.reconciledWith){ Add-DerivedCandidate $cands $in.source.reconciledWith.allRows $false $in.type @{ der=$id }; Add-DerivedCandidate $cands $in.source.reconciledWith.account $false $in.type @{ der=$id } }
          }
        }
      }
      if($hasCmp){
        Add-DerivedCandidate $cands $e.comparison.displayDelta     $true 'percent' @{ der=$id; fig=$true; approx=($e.comparison.approximate -eq $true) }
        Add-DerivedCandidate $cands $e.comparison.displayDeltaLow  $true 'percent' @{ der=$id; fig=$true; bound=$true }
        Add-DerivedCandidate $cands $e.comparison.displayDeltaHigh $true 'percent' @{ der=$id; fig=$true; bound=$true }
        if($e.comparison.displayDeltaLow -and $e.comparison.displayDeltaHigh){ [void]$ranges.Add(@([string]$e.comparison.displayDeltaLow,[string]$e.comparison.displayDeltaHigh)) }
      }
      # (the reported counterpart is NOT indexed: a derived line sits in its platform's own section, where
      #  the headline already traces with its own comparison flag)
      # the tool's own caveats, and the formula (which quotes facts row labels that may hold digits -
      # "Promo 2500"): quotable on the anchored line, never comparison evidence
      foreach($s in (@($e.notes) + @($e.formula))){
        if(-not $s){ continue }
        foreach($t in @(Get-MeasureTokens ([string]$s))){ [void]$cands.Add([ordered]@{ value=$t.value; type=$t.type; hasComparison=$false; ulp=(Get-Ulp $t.raw); der=$id; fig=$false; approx=$false; bound=$false; neg=$false }) }
      }
    }
    # NOT indexed, by design: label, requestSource, and (for a refused entry) reasons - request text.
    $idx[$id] = @{ entry=$e; resolved=$resolved; stale=$stale; cands=$cands; ranges=$ranges; markRx=(Get-DerivedMarkRx $e.platformName); seen=$false; formulaSeen=$false }
  }
  return $idx
}
function Get-DerivedVisible($s){
  # what the client sees of a line: comments out, curly quotes straightened, whitespace collapsed
  $t = ([string]$s) -replace '<!--.*?-->',''
  $t = $t -replace ('[' + [char]0x2018 + [char]0x2019 + ']'),"'"
  return ($t -replace '\s+',' ')
}
function Test-DerivedLine($line,$ders,$derIndex,$sectionHeader,$effPlatform,$tokHits,$sectionKind){
  # Runs once per TRACED body line, after its tokens were matched ($tokHits = @{tok;hits} per token).
  # Marks each anchored entry as seen - an anchor in a heading, in Recommendations or split across
  # lines never gets here as a counted anchor, so it never counts as surfacing.
  $out = New-Object System.Collections.ArrayList
  if(@($ders).Count -eq 0){ return $out }
  $visible = Get-DerivedVisible $line
  $norm = ([string]$line) -replace $script:DashRx,'-'      # the text the tokenizer indexed (same length)
  $add = { param($type,$did,$detail) [void]$out.Add([ordered]@{ type=$type; section=$sectionHeader; detail=$detail; snippet=[string]$did }) }
  if($sectionKind -eq 'recommendations'){
    foreach($did in @($ders | Select-Object -Unique)){ & $add 'derived-in-recommendations' $did "derived metric '$did' is anchored in Recommendations; cite derived figures in the platform section and refer to them here by name only" }
    return $out
  }
  if($visible -match '<[A-Za-z/][^>]*>'){ & $add 'derived-line-html' ($ders -join ',') 'a line citing a derived metric must not contain HTML tags (text inside a tag can be hidden from the client)' }
  foreach($did in @($ders | Select-Object -Unique)){
    if(-not $derIndex.ContainsKey($did)){ & $add 'unknown-derived-anchor' $did "derived anchor '$did' is not in facts.derivedMetrics"; continue }
    $d = $derIndex[$did]; $e = $d.entry
    $want = [string]$e.platformId
    if(($want -and ([string]$effPlatform -ne $want)) -or (-not $want -and $effPlatform)){
      & $add 'derived-wrong-platform' $did $(if($want){ "derived metric '$did' belongs to platform '$want': cite it in that platform's own section" } else { "derived metric '$did' has no platform: state it outside the platform sections" })
      continue
    }
    $d.seen = $true
    if($d.stale){ continue }      # reported once, by Test-DerivedSurfacing
    if(-not $d.resolved){
      # a refusal is STATED, in words, with no figure standing in for the metric that was refused
      if($visible -notmatch $script:DerRefuseRx){ & $add 'derived-refusal-unstated' $did "derived metric '$did' was refused: its line must say it could not be calculated" }
      if(@($tokHits).Count -gt 0){ & $add 'derived-refused-figure' $did "derived metric '$did' was refused: its line must not carry a figure" }
      continue
    }
    $mine = @($tokHits | Where-Object { @($_.hits | Where-Object { $_.der -eq $did }).Count -gt 0 })
    # the marker is owed by any line with a number that traces ONLY through this entry
    $only = @($mine | Where-Object { @($_.hits | Where-Object { -not $_.der }).Count -eq 0 })
    if($only.Count -gt 0 -and ($visible -notmatch $d.markRx)){
      & $add 'derived-marker-missing' $did "line citing derived metric '$did' must say so in one phrase: 'derived - not a figure $($e.platformName) reports', 'calculated, not reported by $($e.platformName)' or 'computed: $($e.platformName) does not report it'"
    }
    if($e.formula -and $visible.ToLowerInvariant().Contains((Get-DerivedVisible $e.formula).ToLowerInvariant())){ $d.formulaSeen = $true }
    # spans of a properly written range: "between <low> and <high>" / "from <low> to <high>"
    $spans = @()
    foreach($rg in $d.ranges){
      $lo = [regex]::Escape($rg[0]); $hi = [regex]::Escape($rg[1])
      foreach($m in [regex]::Matches($norm,('(?i)\bbetween\s+' + $lo + '\s+and\s+' + $hi + '|\bfrom\s+' + $lo + '\s+to\s+' + $hi))){ $spans += ,@($m.Index,($m.Index+$m.Length)) }
    }
    foreach($th in $mine){
      $fig = @($th.hits | Where-Object { $_.der -eq $did -and $_.fig })
      if($fig.Count -eq 0){ continue }
      $tokUlp = Get-Ulp $th.tok.raw
      # quoted at the figure's own precision - a rounder number ("$42" for $42.27) is not the figure
      if(@($fig | Where-Object { [double]$_.ulp -ge ([double]$tokUlp - 1e-12) }).Count -eq 0 -and @($th.hits | Where-Object { -not $_.der }).Count -eq 0){
        & $add 'derived-rounded' $did "'$($th.tok.raw)' is a rounded form of a derived figure; quote the figure as given"
        continue
      }
      if(@($fig | Where-Object { $_.approx -or $_.bound }).Count -eq 0){ continue }
      $ti = [int]$th.tok.index
      if(@($spans | Where-Object { $ti -ge $_[0] -and $ti -lt $_[1] }).Count -gt 0){ continue }
      if($norm.Substring(0,$ti) -match $script:DerApproxEndRx){ continue }
      & $add 'derived-approximation-missing' $did "'$($th.tok.raw)' is an approximate derived figure (its inputs are rounded): put 'about' directly before each such figure, or give its range as 'between <low> and <high>'"
    }
  }
  return $out
}
function Test-DerivedUntraced($text,$globalCands,$derIndex,$sectionHeader){
  # Recommendations is not traced, so a derived figure could be written there with no anchor and no
  # marker. A number there that matches a derived figure and no measured fact is refused, and so is a
  # derived anchor (it would otherwise look like surfacing).
  $out = New-Object System.Collections.ArrayList
  if($derIndex.Count -eq 0){ return $out }
  $figs = New-Object System.Collections.ArrayList
  foreach($k in $derIndex.Keys){ foreach($c in $derIndex[$k].cands){ if($c.fig){ [void]$figs.Add($c) } } }
  foreach($ln in ((([string]$text) -replace "`r`n","`n") -split "`n")){
    foreach($m in [regex]::Matches($ln,$script:DerAnchorRx)){
      [void]$out.Add([ordered]@{ type='derived-in-recommendations'; section=$sectionHeader; detail="derived metric '$($m.Groups[1].Value)' is anchored in Recommendations; cite derived figures in the platform section and refer to them here by name only"; snippet=$m.Groups[1].Value })
    }
    foreach($tok in @(Get-MeasureTokens $ln)){
      if(@(Find-Candidates $tok $figs).Count -gt 0 -and @(Find-Candidates $tok $globalCands).Count -eq 0){
        [void]$out.Add([ordered]@{ type='derived-misuse'; section=$sectionHeader; detail="'$($tok.raw)' is a derived figure; it may be cited only on its anchored line in the platform section, not in Recommendations"; snippet=$tok.raw })
      }
    }
  }
  return $out
}
function Test-DerivedSurfacing($reportText,$derIndex){
  # Every requested derived metric is surfaced on a traced body line of its platform section (a refusal
  # is stated, not silently dropped), and a surfaced resolved one states its formula - the facts
  # `formula`, verbatim - on a line carrying its anchor.
  $out = New-Object System.Collections.ArrayList
  if($derIndex.Count -eq 0){ return $out }
  # (a comment spanning lines is rejected for every report by Test-MultilineComments in _CloserGaps.ps1)
  foreach($did in @($derIndex.Keys | Sort-Object)){
    $d = $derIndex[$did]
    if($d.stale){
      [void]$out.Add([ordered]@{ type='derived-stale-entry'; section='(facts)'; detail="derived metric '$did' was written by an older version of the tool (or rests on a request-asserted widget) - re-run Resolve-SwydoMetric.ps1"; snippet=[string]$did })
      continue
    }
    if(-not $d.seen){
      $why = if($d.resolved){ 'requested derived metric not surfaced' } else { 'requested derived metric was REFUSED and the report does not say so' }
      [void]$out.Add([ordered]@{ type='unsurfaced-derived'; section='(report)'; detail="$why (no body line of its platform section carries <!-- derived:$did -->)"; snippet=[string]$did })
      continue
    }
    if($d.resolved -and $d.entry.formula -and -not $d.formulaSeen){
      [void]$out.Add([ordered]@{ type='derived-formula-missing'; section='(report)'; detail="derived metric '$did' is cited but its formula is never stated on a line carrying its anchor; quote it once verbatim: $($d.entry.formula)"; snippet=[string]$did })
    }
  }
  return $out
}

# modeled estimates (Invoke-SwydoForecast.ps1): rules live in _EstimateCheck.ps1, the closer only hooks them
. "$PSScriptRoot\_EstimateCheck.ps1"
# headings traced, comments on one line (ANLZ-aModeledGap-2)
. "$PSScriptRoot\_CloserGaps.ps1"

function Invoke-Closer($reportText, $facts, [switch]$TraceRecs){
  $violations = New-Object System.Collections.ArrayList
  $measured = 0; $traced = 0
  # a lone CR is a line break to every Markdown renderer; without this, text after it rode on the
  # previous line (e.g. on the untraced title)
  $reportText = ((([string]$reportText) -replace "`r`n","`n") -replace "`r","`n")
  $index = Build-FactIndex $facts
  $estIndex = Build-EstimateIndex $facts
  $derIndex = Build-DerivedIndex $facts
  $sections = Split-Sections $reportText

  # 1 + 2: per-LINE number tracing + comparison guard. A finding's numbers (byFid) are in scope ONLY
  # for the line that echoes its <!-- finding:fid --> - the finding's numbers and the fid must sit on
  # the same line (per report-template). Line scope (not paragraph) stops a fabricated number on a
  # sibling line from borrowing a co-located finding's number.
  $ctxPlatform = $null; $ctxLevel = 0   # last-seen platform section, for scoping unanchored subsections
  foreach($sec in $sections){
    if($sec.kind -eq 'recommendations' -and -not $TraceRecs){ foreach($ev in @(Test-EstimateUntraced ([string]$sec.header + "`n" + $sec.text) $index.global $estIndex $sec.header)){ [void]$violations.Add($ev) } }
    if($sec.kind -eq 'recommendations' -and -not $TraceRecs){ foreach($dv in @(Test-DerivedUntraced ([string]$sec.header + "`n" + $sec.text) $index.global $derIndex $sec.header)){ [void]$violations.Add($dv) } }
    if($sec.kind -eq 'recommendations' -and -not $TraceRecs){ continue }
    # C1: more than one platform anchor in one section is ambiguous (silent-take-first would mis-scope)
    if($sec.platformIdCount -gt 1){
      [void]$violations.Add([ordered]@{ type='ambiguous-platform-anchor'; section=$sec.header; detail="section carries $($sec.platformIdCount) platform anchors; expected at most one"; snippet=[string]$sec.platformId })
    }
    # Resolve the section's effective platform. Precedence: explicit anchor > header text naming a
    # known platform > inheritance from an enclosing (deeper) platform section. A section is NEVER
    # silently widened to global just because it omitted the anchor - that laundered wrong-platform
    # numbers (a missing anchor, unlike a wrong one, used to fall through to global).
    #   $eff:  a platformId -> that scope;  '' -> empty scope (broken anchor);  $null -> global.
    $eff = $null
    if($sec.platformId){
      if($index.byPlatform.ContainsKey($sec.platformId)){ $eff = $sec.platformId }
      else {
        $eff = ''   # C2: unknown/typo anchor -> empty scope + flag (do NOT fall back to global)
        [void]$violations.Add([ordered]@{ type='unknown-platform-anchor'; section=$sec.header; detail="platform anchor '$($sec.platformId)' not in facts.platforms"; snippet=[string]$sec.platformId })
      }
      $ctxPlatform = $eff; $ctxLevel = $sec.level
    } else {
      # Resolve by header text, but ONLY when the header plausibly IS a platform section (names exactly
      # one platform, word-boundary, not a comparison/portfolio header). Nested names (Google / Google
      # Ads) collapse to the most specific; a header naming several distinct platforms stays global.
      $named = $null
      $isCompare = ($sec.header -match '(?i)\b(vs|versus|compar\w*|across|combined|portfolio|blended|overall|total)\b')
      if(-not $isCompare){
        $nm = @()
        foreach($pn in $index.nameToId.Keys){
          if($pn -and ($sec.header -match ('(?i)(?<![A-Za-z0-9])' + [regex]::Escape([string]$pn) + '(?![A-Za-z0-9])'))){ $nm += [string]$pn }
        }
        if($nm.Count -gt 0){
          $longest = @($nm | Sort-Object { $_.Length } -Descending)[0]
          $distinct = @($nm | Where-Object { -not $longest.ToLower().Contains($_.ToLower()) })
          if($distinct.Count -eq 0){ $named = $index.nameToId[$longest] }   # nested -> most specific; else global
        }
      }
      if($named){ $eff = $named; $ctxPlatform = $eff; $ctxLevel = $sec.level }
      elseif($ctxPlatform -and $sec.level -gt $ctxLevel){ $eff = $ctxPlatform }   # deeper subsection inherits
      else { $eff = $null; if($sec.level -le $ctxLevel){ $ctxPlatform = $null; $ctxLevel = $sec.level } }
    }
    if($null -eq $eff){ $base = $index.global }
    elseif($eff -eq ''){ $base = (New-Object System.Collections.ArrayList) }
    else { $base = $index.byPlatform[$eff] }
    # the heading text is traced too, in its own section's scope (it used to escape every check)
    foreach($line in (@(Get-HeadingTraceLine $sec $TraceRecs $facts) + @(($sec.text -replace "`r`n","`n") -split "`n"))){
      $fids = @(); foreach($fm in [regex]::Matches($line,'<!--\s*finding:([^\s]+?)\s*-->')){ $fids += $fm.Groups[1].Value }
      $anns = @(); foreach($am in [regex]::Matches($line,'<!--\s*annotation:([^\s]+?)\s*-->')){ $anns += $am.Groups[1].Value }
      $cands = New-Object System.Collections.ArrayList
      foreach($c in $base){ [void]$cands.Add($c) }
      foreach($fid in $fids){ if($index.byFid.ContainsKey($fid)){ foreach($c in $index.byFid[$fid]){ [void]$cands.Add($c) } } }
      foreach($aid in $anns){ if($index.byAnnotation.ContainsKey($aid)){ foreach($c in $index.byAnnotation[$aid]){ [void]$cands.Add($c) } } }
      # derived metrics: in scope ONLY on the line echoing <!-- derived:id -->, which must carry the marker
      $ders = @(); foreach($dm in [regex]::Matches($line,$script:DerAnchorRx)){ $ders += $dm.Groups[1].Value }
      foreach($did in $ders){ if($derIndex.ContainsKey($did)){ foreach($c in $derIndex[$did].cands){ [void]$cands.Add($c) } } }
      $derHits = New-Object System.Collections.ArrayList   # this line's traced tokens, judged below by Test-DerivedLine
      # modeled estimates: in scope ONLY on a line echoing <!-- estimate:id --> inside 'Estimates (modeled)'
      $ests = @(Get-EstimateAnchors $line)
      foreach($c in @(Get-EstimateLineCandidates $ests $estIndex $sec.header)){ [void]$cands.Add($c) }
      foreach($ev in @(Test-EstimateLine $line $ests $estIndex $sec.header)){ [void]$violations.Add($ev) }
      $cmpMatches = [regex]::Matches($line,$script:CmpRx)
      foreach($tok in @(Get-MeasureTokens $line)){
        $measured++
        $hits = @(Find-Candidates $tok $cands)   # @() -> real array so .Count is reliable (PS 5.1 unwrap)
        if($hits.Count -gt 0){
          $traced++
          if($ders.Count -gt 0){ [void]$derHits.Add(@{ tok=$tok; hits=$hits }) }
        } else {
          if($ders.Count -gt 0){ [void]$derHits.Add(@{ tok=$tok; hits=@() }) }
          [void]$violations.Add([ordered]@{ type='untraceable-number'; section=$sec.header; detail="'$($tok.raw)' ($($tok.type)) has no matching fact in scope"; snippet=$tok.raw })
          foreach($ev in @(Test-EstimateStray $tok $estIndex $sec.header)){ [void]$violations.Add($ev) }
          continue
        }
        # comparison guard: signed token, or a comparative verb near it on the SAME clause (no
        # sentence/clause punctuation between the verb and the number - avoids tainting an unrelated
        # no-comparison metric mentioned later in the same sentence).
        # (a leading minus on a NEGATIVE derived value is the value itself, not a comparison claim)
        $isCmp = ($tok.signed -and (@($hits | Where-Object { $_.neg }).Count -eq 0))
        if(-not $isCmp){
          $tEnd = if($null -ne $tok.end){ [int]$tok.end } else { $tok.index + $tok.raw.Length }
          foreach($cm in $cmpMatches){
            $vEnd = $cm.Index + $cm.Length
            if($vEnd -le $tok.index){ $gap = $line.Substring($vEnd, $tok.index - $vEnd) }
            elseif($cm.Index -ge $tEnd){ $gap = $line.Substring($tEnd, $cm.Index - $tEnd) }
            else { continue }
            if($gap.Length -le 25 -and $gap -notmatch '[.;,:]'){ $isCmp=$true; break }
          }
        }
        if($isCmp){
          # a hit satisfies a comparison claim only if it has comparison data. Owner-annotation numbers do
          # NOT: notes are no longer quoted to the client, so a comparative verb beside a note figure would
          # read as a measured period-over-period claim the facts cannot back.
          $anyCmp = $false; foreach($h in $hits){ if($h.hasComparison){ $anyCmp=$true; break } }
          if(-not $anyCmp){
            [void]$violations.Add([ordered]@{ type='comparison-without-data'; section=$sec.header; detail="comparison claim on '$($tok.raw)' but the matching fact(s) have no comparison data"; snippet=$tok.raw })
          }
        }
      }
      # derived metrics: marker, refusal wording, approximate wording, platform - judged on the traced line
      foreach($dv in @(Test-DerivedLine $line $ders $derIndex $sec.header $eff $derHits $sec.kind)){ [void]$violations.Add($dv) }
    }
  }

  # 3a: surfacing gate - findings sev>=major OR requiresDownstreamData must echo their fid
  $reqDownSurfaced = $false
  if($facts.findings){
    foreach($cat in @('wins','losses','anomalies','discrepancies','dataGaps')){
      foreach($f in @($facts.findings.$cat)){
        $sev = [string]$f.severity
        $mustSurface = ($sev -in @('major','critical','high')) -or ($f.requiresDownstreamData -eq $true)
        if(-not $mustSurface){ continue }
        $fid = [string]$f.fid
        # delimited anchor match (NOT bare .Contains): 'finding:ANOM#1' is a substring of
        # 'finding:ANOM#10', so a required #1 could be masked by an echoed #10.
        $fidAnchored = $fid -and ($reportText -match ('<!--\s*finding:' + [regex]::Escape($fid) + '\s*-->'))
        if($fidAnchored){
          if($f.requiresDownstreamData -eq $true){ $reqDownSurfaced = $true }
        } else {
          $sn = [string]$f.statement; if($sn.Length -gt 80){ $sn = $sn.Substring(0,80) + '...' }
          [void]$violations.Add([ordered]@{ type='unsurfaced-finding'; section=$cat; detail="[$($f.ruleId) sev=$sev] not surfaced (missing <!-- finding:$fid -->)"; snippet=$sn })
        }
      }
    }
  }

  # 3b: every required caveat must appear. Object caveats {id,text} are matched by their
  #     <!-- caveat:id --> anchor (per-caveat, forward-compatible); legacy string caveats fall
  #     back to a 'seasonalit' keyword grep (fires at most once).
  if($facts.meta){
    $legacyMissingFlagged = $false
    foreach($cav in @($facts.meta.comparisonCaveats)){
      if($null -eq $cav){ continue }
      if($cav -is [string]){
        if(-not $legacyMissingFlagged -and ($reportText -notmatch '(?i)seasonalit')){
          [void]$violations.Add([ordered]@{ type='missing-caveat'; section='(report)'; detail='comparisonCaveats present but no seasonality caveat in report'; snippet='seasonality' })
          $legacyMissingFlagged = $true
        }
      } else {
        $cid = [string]$cav.id
        # delimited anchor (same prefix-collision hazard as fids: caveat:s1 vs caveat:s10)
        if($cid -and -not ($reportText -match ('<!--\s*caveat:' + [regex]::Escape($cid) + '\s*-->'))){
          [void]$violations.Add([ordered]@{ type='missing-caveat'; section='(report)'; detail="caveat '$cid' not surfaced (missing <!-- caveat:$cid -->)"; snippet=$cid })
        }
      }
    }
  }

  # 3c: a surfaced requiresDownstreamData finding needs a downstream/lead-quality clause somewhere
  if($reqDownSurfaced -and ($reportText -notmatch $script:DownRx)){
    [void]$violations.Add([ordered]@{ type='missing-downstream-caveat'; section='(report)'; detail='a surfaced requiresDownstreamData finding has no downstream/lead-quality clause'; snippet='downstream/lead-quality' })
  }

  # a comment spanning lines can hide text from the client copy only (it strips across lines)
  foreach($mv in @(Test-MultilineComments $reportText)){ [void]$violations.Add($mv) }

  # 4: credential hygiene (fail-closed)
  foreach($cm in [regex]::Matches($reportText,$script:CredRx)){
    [void]$violations.Add([ordered]@{ type='credential-leak'; section='(report)'; detail='report contains a Swydo share-key pattern'; snippet=$cm.Value })
  }

  # 5: completeness. A report built on an extraction that could not finish is not publishable, no
  # matter how cleanly its numbers trace - they may be totals over partial data. Fires ONLY on an
  # explicit $false, so every facts file written before EXTR-aPatientHarvest-1 (no such key) passes
  # exactly as it did; this is what makes the gate inert by construction rather than by a flag.
  if($facts.meta -and ($facts.meta.PSObject.Properties.Name -contains 'extractionComplete') -and ($facts.meta.extractionComplete -eq $false)){
    $incIds = @(@($facts.meta.incompleteWidgets) | ForEach-Object { [string]$_ } | Where-Object { $_ })
    $sn = ($incIds -join ',')
    if($sn.Length -gt 80){ $sn = $sn.Substring(0,80) + '...' }
    [void]$violations.Add([ordered]@{ type='incomplete-extraction'; section='(facts)'
      detail=("facts declare extractionComplete=false (" + @($incIds).Count + " widget(s) incomplete) - re-extract before publishing"); snippet=$sn })
  }

  # 6: derived metrics - every requested one surfaced, and a cited one states its formula once
  foreach($dv in @(Test-DerivedSurfacing $reportText $derIndex)){ [void]$violations.Add($dv) }

  # 7: modeled estimates - presented when produced, always with their range and a not-measured statement
  foreach($ev in @(Test-EstimateSurfacing $reportText $estIndex)){ [void]$violations.Add($ev) }

  return [ordered]@{ measuresChecked=$measured; traced=$traced; violations=$violations }
}

function Strip-Anchors($text){
  # Produce the client-facing copy: remove the machine anchors (<!-- platform/finding/caveat:... -->,
  # and any HTML comment), trim the trailing whitespace they leave, and collapse the resulting blank
  # runs. Deterministic: the published file is the VERIFIED text minus comments - no number can change.
  $t = (([string]$text) -replace "`r`n","`n") -replace "`r","`n"
  $t = $t -replace '(?s)<!--.*?-->',''
  $t = ($t -split "`n" | ForEach-Object { $_ -replace '[ \t]+$','' }) -join "`n"
  return ($t -replace '\n{3,}', "`n`n")
}

if($DefineOnly){ return }

# ---- run ----
if(-not $Report -or -not $Facts){ Write-Error 'Usage: Test-ReportNumbers.ps1 -Report <report.md> -Facts <facts.json>'; exit 2 }
if(-not (Test-Path $Report)){ Write-Error "Report not found: $Report"; exit 2 }
if(-not (Test-Path $Facts)){ Write-Error "Facts not found: $Facts"; exit 2 }

$reportText = [IO.File]::ReadAllText($Report)
$factsText  = [IO.File]::ReadAllText($Facts)
# NB: name the parsed object $factsObj, NOT $facts - $facts collides (case-insensitively) with the
# [string]-typed $Facts param and would coerce the PSCustomObject back to a string.
$factsObj = $factsText | ConvertFrom-Json

$res = Invoke-Closer $reportText $factsObj -TraceRecs:$TraceRecommendations

Write-Host ("Test-ReportNumbers: {0} measure numbers checked, {1} traced, {2} violation(s)." -f $res.measuresChecked,$res.traced,$res.violations.Count)
if($res.violations.Count -eq 0){
  Write-Host 'PASS - all numbers trace; required findings/caveats present; no credential leak.'
  if($PublishTo){
    [IO.File]::WriteAllText($PublishTo, (Strip-Anchors $reportText), (New-Object Text.UTF8Encoding($false)))
    Write-Host ("published client report (anchors stripped) -> {0}" -f $PublishTo)
  }
  exit 0
}
# NB: on FAIL we deliberately do NOT publish - no clean deliverable is produced for a report that
# hasn't passed verification.
$byType = $res.violations | Group-Object { $_.type }   # script-block: reads the key off the ordered-dict
foreach($grp in $byType){
  Write-Host ''
  Write-Host ("[{0}] x{1}" -f $grp.Name,$grp.Count)
  foreach($v in $grp.Group){ Write-Host ("  - ({0}) {1}" -f $v.section,$v.detail) }
}
Write-Host ''
Write-Host ("FAIL - {0} violation(s)." -f $res.violations.Count)
exit 1
