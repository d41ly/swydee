<#
.SYNOPSIS
  Deterministic analysis of a Swydo v2 extraction -> analysis-facts JSON. Offline, no network.
  The /swydee skill's model layer narrates ONLY from these facts (never computes numbers).
.DESCRIPTION
  Reads a schemaVersion:2 extraction (from Get-SwydoReport.ps1), scrubs the share credential,
  validates the schema, derives the reporting period, and computes role-qualified, pre-formatted
  facts: per-platform headline tables, portfolio totals, and rule-based findings
  (wins/losses/anomalies/discrepancies/data-gaps). Owns ALL rounding; emits display strings.

  Build status: FOUNDATION increment - pure helpers (unit/direction/additive/period), credential
  scrub + schema gate, headline + portfolio compute, universal findings (wins/losses, additive &
  non-additive & cross-widget discrepancies, data-gaps). NEXT increments (per spec S13.12): the
  full per-category effort->result / ranking-drop / budget-constrained rules, timeSeries block,
  segment-divergence, and the report/closer/skill layer. See SWYDEE_SKILL_SPEC S13.
.PARAMETER DefineOnly
  Load functions and return without running (for dot-sourced unit tests).
#>
param(
  [string]$InFile,
  [string]$OutDir,
  [double]$WinLossPct = 10.0,   # |delta%| >= this on a directional metric => win/loss
  [int]$SmallN = 30,            # moved-side events below this => confidence:low
  [double]$BrandSharePct = 25.0,# U10/D11: rule (b) dominance gate - matched brand set must be >= this % of outcome total
  [double]$ScopeFullPct = 0.95, # ANLZ-9 D2: widgetTotal/canonicalTotal at or above this => full scope, no disclosure
  [double]$ScopeOverPct = 1.05, # ANLZ-9 D2: above this the widget total EXCEEDS the account total (a cross-tab), disclosed
  [string[]]$NotesFile,         # optional plain-text notes file(s) ingested as annotations: the account owner's internal notes for the analyst, never shown to the client
  [switch]$DefineOnly
)
$ErrorActionPreference = "Stop"
# ANLZ-aCandidTally-1 S1/B3: the row-map key space is single-sourced with the extractor. Above the
# -DefineOnly guard because Resolve-CellKeys consumes Get-UniqKeySeq.
. "$PSScriptRoot\_KeySpace.ps1"

# ============================ config ============================
$script:CategoryMap = @{
  'google-adwords'='ads'; 'facebook-ads'='ads'; 'bing-ads'='ads'; 'microsoft-advertising'='ads'
  'linkedin-ads'='ads'; 'tiktok-ads'='ads'; 'pinterest'='ads'; 'snapchat'='ads'; 'twitter-ads'='ads'
  'reddit-ads'='ads'; 'adroll'='ads'
  'google-analytics-4'='web-analytics'
  'semrush'='seo'; 'se-ranking'='seo'; 'accuranker'='seo'; 'trueranker'='seo'
  'mailchimp'='email-crm'; 'klaviyo'='email-crm'; 'activecampaign'='email-crm'; 'hubspot'='email-crm'
  'shopify'='ecommerce'; 'callrail'='calls'; 'ctm'='calls'
}
# Per-category rule config (spec 13.12): effort->result pairs (metric-part regexes) generalize
# "effort with no result"; 'constrained'/'ranking' drive category-special rules. Metric-parts are lowercased.
$script:RuleCfg = @{
  'ads'           = @{ effort=@(@{e='(cost_micros|(^|_)cost$|spend)';r='(conversion|lead)'}, @{e='impression';r='(conversion|lead)'}); constrained='(search_lost_is|impression_share)' }
  'web-analytics' = @{ effort=@(@{e='session';r='conversion'}, @{e='(^|_)user';r='conversion'}) }
  'seo'           = @{ effort=@(@{e='impression';r='click'}); ranking='((^|_)position|(^|_)rank)' }
  'email-crm'     = @{ effort=@(@{e='send';r='open'}, @{e='open';r='click'}) }
  'ecommerce'     = @{ effort=@(@{e='session';r='order'}, @{e='add_to_cart';r='order'}) }
  'calls'         = @{ effort=@(@{e='(^|_)call';r='(qualified|converted)'}) }
}
# ============================ pure helpers ============================
function Get-MetricPart($id){ if($null -eq $id){ return '' }; $s=($id -split ':',2); $p=if($s.Count -gt 1){$s[1]}else{$s[0]}; return $p.ToLower() }
function Get-ProviderId($id){ if($null -eq $id){ return '' }; return ($id -split ':')[0] }
function Get-Category($providerId){ $c=$script:CategoryMap[$providerId]; if($c){ return $c } return 'other' }
# Direction over the FULL metric part (handles compound ids like costPerActionType::link_click).
# lower-better checked FIRST so cost_per_conversion (cost + conversion) resolves to lower.
function Get-Direction($id){
  $p = Get-MetricPart $id
  if($p -match 'cost|cpc|cpm|cpa|cpl|bounce|unsubscrib|spam|refund_rate|missed|search_lost_is|(^|_)position$|(^|_)rank|frequency'){ return 'lower-better' }
  if($p -match 'conversion|click|impression|reach|lead|ctr|roas|revenue|order|session|user|open|engag|quality|sends|score'){ return 'higher-better' }
  return 'neutral'   # spend, amount_spent, budget, unknown
}
# Additive = a summable count/total. Ratios/rates/averages/dedup metrics are NOT additive.
function Test-Additive($id){
  $p = Get-MetricPart $id
  if($p -match 'reach|frequency|ctr|_rate|average|avg|position|rank|roas|aov|cpc|cpm|cpa|cpl|share|score|cost_per|costper'){ return $false }
  if($p -match 'impression|click|conversion|lead|spend|cost_micros|(^|_)cost$|session|user|order|send|open|revenue|(^|_)call|phone_call|amount_spent|value'){ return $true }
  return $false
}
# ANOM_BUDGET_CONSTRAINED context: the plain Search impression share headline entry, or $null.
# Exact id suffix ':search_impression_share' only - a loose 'impression_share' match also hits
# search_exact_match_impression_share (and last-match-wins quoted it). No plain metric -> $null.
function Find-SearchImpressionShare($headline){
  if(-not $headline){ return $null }
  foreach($k in $headline.Keys){ $e=$headline[$k]; if([string]$e.id -match ':search_impression_share$' -and $null -ne $e.displayCurrent){ return $e } }
  return $null
}
function Test-Money($id,$unit,$currency){
  if($unit -eq 'micros' -and $currency){ return $true }
  $p = Get-MetricPart $id
  return [bool]($p -match '(cost|spend|cpc|cpm|cpa|cpl|revenue|budget|amount_spent|cost_per)')
}
# What FORM the value takes in prose, so the closer can require prose-token type to match (kills $1.1 vs 1.1%).
# Order matters: fraction first, then ratio-like, then money (id-gated + non-money-micros denylist), else number.
function Metric-Type($id,$unit,$currency){
  $p = Get-MetricPart $id
  if($unit -eq 'fraction'){ return 'percent' }
  if($p -match 'roas|frequency|(^|_)score|quality|(^|_)position|(^|_)rank|aov|per_user|(^|_)ratio$'){ return 'ratio' }
  if($p -notmatch 'engagement_time|_time_micros|duration|(^|_)seconds' -and $p -match 'cost|spend|cpc|cpm|cpa|cpl|revenue|budget|amount_spent|cost_per'){ return 'currency' }
  return 'number'
}
$script:CurSym = @{ USD='$'; EUR=([char]0x20AC); GBP=([char]0xA3); CAD='CA$'; AUD='A$' }  # char-codes: keep source pure-ASCII (PS 5.1 reads UTF-8-no-BOM as ANSI)
function Format-Metric($id,$unit,$value,$currency){
  if($null -eq $value){ return $null }
  if($unit -eq 'micros'){
    $base = [double]$value/1e6
    if(Test-Money $id $unit $currency){
      $sym = if($currency -and $script:CurSym[$currency]){ $script:CurSym[$currency] } elseif($currency){ "$currency " } else { '$' }
      return ("{0}{1:N2}" -f $sym,$base)
    }
    return ("{0:N2}" -f $base)   # non-money micros (e.g. GA4 seconds)
  }
  if($unit -eq 'fraction'){ return ("{0:N1}%" -f ([double]$value*100)) }
  # counts: integer unless clearly fractional
  $d=[double]$value
  if([math]::Abs($d - [math]::Round($d)) -lt 1e-9){ return ("{0:N0}" -f $d) }
  return ("{0:N1}" -f $d)
}
# U7a/R14: smallest represented step for a metric VALUE. MUST mirror Format-Metric's format specifiers AND its
# runtime integer-vs-fractional branch (kept adjacent so drift is caught by test U7a-T0). Value-aware: a
# fractional count/ratio (conversions 12.7, ROAS 4.2) steps by 0.1, an integer count by 1.0.
function Get-MetricUlp($id,$unit,$currency,$value){
  if($unit -eq 'micros'){ return 0.01 }               # N2
  if($unit -eq 'fraction'){ return 0.001 }             # {value*100:N1}% => 0.1% == 0.001 fraction
  # NB: money is N2 (0.01) ONLY when unit=='micros' (handled above). A money-id with a NULL/other unit is
  # rendered by Format-Metric as a COUNT (N0/N1), so it MUST fall through to the value-aware branch - do NOT
  # return 0.01 on the money id-pattern alone, or #4/#5 tolerance collapses and false-fires on rounding (R14).
  if($null -ne $value -and ([math]::Abs([double]$value - [math]::Round([double]$value)) -lt 1e-9)){ return 1.0 }
  return 0.1                                            # fractional count / ratio-typed (unit null)
}
function Get-DeltaPct($cur,$prev){
  if($null -eq $cur -or $null -eq $prev){ return $null }
  $p=[double]$prev; if($p -eq 0){ if([double]$cur -eq 0){ return 0.0 } else { return $null } }  # NEW/undefined
  return [math]::Round(((([double]$cur)-$p)/[math]::Abs($p))*100,1)
}
function Format-Delta($d){ if($null -eq $d){ return $null }; return ("{0:+0.0;-0.0;0.0}%" -f $d) }
# human dimension label (mirror extractor DimName intent)
function Get-DimLabel($c){
  if($null -eq $c){ return $null }
  if($c -is [string]){ return $c }
  $cands=@(); foreach($p in $c.PSObject.Properties){ $v=$p.Value; if($v -is [string] -and $v -match '[A-Za-z]' -and $v.Length -lt 160 -and $v -notmatch '^https?://' -and $v -notmatch '^[\w-]+/\d+$'){ $cands+=@{k=$p.Name;v=$v} } }
  if($cands.Count -eq 0){ return '(group)' }
  $named=@($cands | Where-Object {$_.k -match 'name|text|keyword|title'}); if($named.Count -gt 0){ return $named[0].v }
  return $cands[-1].v
}
function Test-GroupRow($label){ return ($null -eq $label -or $label -eq '(group)' -or $label -eq 'All') }
# ANLZ-aUniformLattice-9 D3: the row label for STATEMENT TEXT only. Row-Label returns one dimension
# value and has 21 call sites (the group-row filter, the published rows[].label, both time-series
# sort keys, Get-DetailSumFindings) - changing it in place would flip published labels and alter
# which rows survive filtering. So this WRAPS it instead of replacing it.
# On a 2-dim widget Row-Label returns only the first value, which is how two widgets both emitted a
# row called 'facebook' with different numbers. Sentinels are dropped rather than joined, so an
# internal '(group)' never reaches a client, and an all-sentinel row falls back to Row-Label.
function Row-LabelFull($row){
  $vals=@()
  if($row -and $row.dimensions){
    foreach($p in @($row.dimensions.PSObject.Properties)){
      $v=$p.Value
      if($null -eq $v){ continue }
      $sv=[string]$v
      if([string]::IsNullOrWhiteSpace($sv)){ continue }
      if(Test-GroupRow $sv){ continue }
      $vals+=$sv
    }
  }
  if($vals.Count -eq 0){ return [string](Row-Label $row) }
  return ($vals -join ' / ')
}
# first metric in a widget whose metric-part matches a regex (for config-driven rules)
function Find-Metric($w,$pat){ if($w.metrics){ foreach($m in $w.metrics){ if((Get-MetricPart $m.id) -match $pat){ return $m } } } return $null }
# U10/D3: does this metric id measure downstream value (conversion value / revenue / ROAS)?
# target-guard FIRST (a target_roas/target_cpa is a bid SETTING, not measured value - it must NOT suppress).
function Test-ValueMetricId($id){
  $p = Get-MetricPart $id
  if($p -match '(?i)(^|_)target'){ return $false }
  return [bool]($p -match 'conversions?_value|conversion_value|action_?values?|value_per_|(^|_)value$|revenue|roas|return_on_ad_spend')
}
# U10/D2: does this widget expose a cross-row cost-efficiency ranking surface?
function Test-RankableCostWidget($w){
  $wdims=@($w.dimensions | Where-Object {$_}); if($wdims.Count -eq 0){ return $false }
  if($wdims[0] -match '(?i)day|week|month|date'){ return $false }
  $detail=@($w.rows | Where-Object { $_.kind -eq 'data' -and -not (Test-GroupRow (Row-Label $_)) })
  if($detail.Count -lt 2){ return $false }
  if(Find-Metric $w 'cost_per_conversion|cost_per.*lead|costperactiontype::lead|(^|_)cpa$|(^|_)cpl$'){ return $true }
  $costM=Find-Metric $w 'cost_micros|(^|_)cost$|spend|amount_spent'
  $outM =Find-Metric $w '(^|:)conversions?$|(^|_)lead|actions::lead'
  return [bool]($costM -and $outM)
}
# U10/D6: deterministic brand-token derivation from the Swydo client entity name (meta.client).
# phrase (>=2 tokens, parentheticals stripped) may FIRE via Test-BrandLabel; abbr/lead ANNOTATE only.
function Get-BrandTokens($clientName){
  $out=[ordered]@{ phrase=$null; abbr=@(); lead=$null }
  $s=[string]$clientName; if([string]::IsNullOrWhiteSpace($s)){ return $out }
  foreach($m in [regex]::Matches($s,'\(([^)]+)\)')){
    foreach($t in ($m.Groups[1].Value -split '[^A-Za-z]+')){ if($t.Length -ge 3){ $out.abbr+=$t.ToLower() } }
  }
  $core=(($s -replace '\([^)]*\)',' ') -replace '\s+',' ').Trim()
  $toks=@($core -split '[^A-Za-z0-9]+' | Where-Object { $_ })
  if($toks.Count -ge 2){ $out.phrase=(($toks -join ' ').ToLower()) }
  if($toks.Count -gt 0 -and $toks[0].Length -ge 4){ $out.lead=$toks[0].ToLower() }
  return $out
}
function Test-PMaxLabel($label){
  return [bool](([string]$label) -match '(?i)((^|[^a-z])p[\s._-]?max([^a-z]|$))|performance[\s._-]*max([^a-z]|$)')
}
# U10/D6-S2: self-declared "brand" (lookahead [\s_-]+new kills "Brand New"/"Brand-New"); S3: full client phrase
# (space-padded Contains so client "Metro Bank" does NOT match campaign "Metro Bankers Golf Promo").
function Test-BrandLabel($label,$tokens){
  $l=[string]$label
  if($l -match '(?i)\bbrand(ed)?\b(?![\s_-]+new\b)'){ return $true }
  if($tokens -and $tokens.phrase){
    $norm=((($l -replace '[^A-Za-z0-9]+',' ') -replace '\s+',' ').Trim().ToLower())
    if((' '+$norm+' ').Contains(' '+$tokens.phrase+' ')){ return $true }
  }
  return $false
}
function Get-MatchedBrandToken($label,$tokens){
  if(-not $tokens){ return $null }
  $norm=' ' + ((([string]$label -replace '[^A-Za-z0-9]+',' ') -replace '\s+',' ').Trim().ToLower()) + ' '
  foreach($t in @($tokens.abbr)){ if($t -and $norm.Contains(" $t ")){ return $t } }
  if($tokens.lead -and $norm.Contains(" $($tokens.lead) ")){ return $tokens.lead }
  return $null
}
# U6: the provider a widget's headline is attributed to (declared provider, else first-metric id-prefix).
# One source of truth for discovery, headline population, and the GAP_NO_ACCOUNT_TOTAL pass so they can't drift.
function Get-WidgetProvider($w){
  if($w.providers -and @($w.providers).Count -gt 0){ return $w.providers[0].id }
  $m0=@($w.metrics); if($m0.Count -gt 0){ return ($m0[0].id -split ':')[0] }
  return $null
}
# U6/D6: a blended (multi-provider) widget is never a headline source.
function Test-Blended($w){ return [bool]($w.providers -and @($w.providers).Count -gt 1) }
function Row-Cur($row,$name){ $c=$row.metrics.$name; if($c -and ($c.current -is [double] -or $c.current -is [int] -or $c.current -is [long] -or $c.current -is [decimal])){ return [double]$c.current } return $null }
function Row-Cmp($row,$name){
  if($script:compareUntrusted){ return $null }   # EXTR-aUniformLattice-1 D5
  $c=$row.metrics.$name; if($c -and ($c.compare -is [double] -or $c.compare -is [int] -or $c.compare -is [long] -or $c.compare -is [decimal])){ return [double]$c.compare } return $null }
# ---- ANLZ-aCandidTally-1: metric cell identity ------------------------------------------------
# Every rule below SELECTS a metric by its ID and then has to READ that metric's own cell. The
# extractor keys rows[].metrics with Uniq-Key (_KeySpace.ps1), not with the display name, so the two
# agree ONLY when the id-selected metric happens to be the first holder of its display name. Reading
# by name published the first holder's number under the second metric's id.
#
# S2/B1: stamp cellKey onto every metric record that lacks one, ONCE over $dataWidgets, before any
# pass runs. Idempotent, and a no-op on a schemaVersion-3 document, which already carries the key.
# On a schemaVersion-2 document the stamped key is the extractor's OWN key, replayed through the
# single-sourced Get-UniqKeySeq, not a guess - which is why B1 retires the shipped
# omit-rather-than-guess branch in Get-Breakdown rather than working around it.
# Tolerant of both record shapes: a PSCustomObject from the extraction JSON, an IDictionary from a
# -DefineOnly fixture.
function Resolve-CellKeys($w){
  if($null -eq $w){ return }
  $mets=@($w.metrics); if($mets.Count -eq 0){ return }
  $keys=Get-UniqKeySeq $mets
  for($i=0;$i -lt $mets.Count;$i++){
    $m=$mets[$i]; if($null -eq $m){ continue }
    $have=$m.cellKey
    if($null -ne $have -and [string]$have -ne ''){ continue }
    if($m -is [System.Collections.IDictionary]){ $m['cellKey']=$keys[$i] }
    else { Add-Member -InputObject $m -NotePropertyName cellKey -NotePropertyValue $keys[$i] -Force }
  }
}
# The row-map key for one metric. Falls back to the display name so a record that never passed
# through Resolve-CellKeys degrades to pre-repair behaviour rather than resolving nothing at all.
function Metric-Key($m){
  $k=$m.cellKey
  if($null -ne $k -and [string]$k -ne ''){ return [string]$k }
  return [string]$m.name
}
# The LABEL for one metric. A display name is written into client-facing statements as well as used
# as a lookup, and repairing the lookup makes an EMPTY display name reachable at those sites for the
# first time, which would publish "Google Ads  900 vs 720 (+25.0%)". A no-op for every non-blank
# display name, so byte-identity holds for an unambiguous report.
function Metric-Label($m){
  $n=[string]$m.name
  if(-not [string]::IsNullOrWhiteSpace($n)){ return $n }
  return (Metric-Key $m)
}
# S9/B5/B7: ambiguity is a per-WIDGET property. Get-UniqKeySeq allocates a fresh probe map per metric
# list, so two single-metric widgets sharing a display name are NOT a collision. Returns the other
# metric ids in THIS widget whose display name is comparer-equal to $m's, or an empty array.
function Get-AmbiguousWith($w,$m){
  $out=@()
  $n=[string]$m.name
  foreach($o in @($w.metrics)){
    if($null -eq $o){ continue }
    if([string]$o.id -eq [string]$m.id -and [string]$o.name -eq $n){ continue }
    if([string]::Equals([string]$o.name,$n,[StringComparison]::OrdinalIgnoreCase)){ $out += [string]$o.id }
  }
  # NO unary comma: `,@()` on an empty array returns a ONE-element array holding an empty array, and
  # every caller here @()-wraps anyway. Get-UniqKeySeq needs the comma because its caller indexes the
  # result directly; this one does not.
  return @($out)
}
# A cell is ambiguity-disclosed when its display name is blank or shared inside its own widget.
function Test-AmbiguousMetric($w,$m){
  if([string]::IsNullOrWhiteSpace([string]$m.name)){ return $true }
  return (@(Get-AmbiguousWith $w $m).Count -gt 0)
}
function Row-Label($row){ $ps=@($row.dimensions.PSObject.Properties); if($ps.Count -gt 0){ return $ps[0].Value } return $null }
function Total-Row($w){
  $t=@($w.rows | Where-Object { $_.kind -eq 'total' }); if($t.Count -gt 0){ return $t[0] }
  # U6/A1 KPI-only fallback: the first data row IS the account total ONLY when the widget carries no
  # dimensions. A dimensioned table with no total row has NO account total here (never promote a slice).
  # @($w.dimensions | Where-Object {$_}) avoids the @($null).Count==1 trap on a null/scalar dimensions prop.
  if(@($w.dimensions | Where-Object {$_}).Count -eq 0){
    $t=@($w.rows | Where-Object { $_.kind -eq 'data' }); if($t.Count -gt 0){ return $t[0] }
  }
  return $null
}
# Row-level breakdown findings for ONE widget (concentration, new/paused, segment-divergence,
# effort->result, share-mismatch). Pure over the widget + $script:RuleCfg; returns a findings array.
# ANLZ-aUniformLattice-9 D2: a row share is a share of whatever its WIDGET totalled, which is not
# necessarily the account total. Resolve the canonical cell from the uniform per-platform view and
# classify. $canon is passed EXPLICITLY, never read from the script scope: PowerShell's dynamic
# scoping would let this function see the run body's $platforms and work end-to-end while failing
# in every -DefineOnly fixture, which is the worst possible shape for a bug.
# Returns @{ clause; scope } - clause is '' when nothing needs disclosing.
# $window 'previous' (EXTR-aPrevPass-1): judge a PREVIOUS-window widget total against the account's
# previous-window cell (the matrix cell's `previous`, already gated by compareUntrusted). Same ladder,
# same clause shape with "previous-period" before the metric label; its scope carries window='previous'.
# The default path is byte-identical to before.
function Get-ScopeDisclosure($canon,$metric,$widgetTotal,$pname,$mlabel,$wUnit,$wCurrency,$window){
  $isPrev = ([string]$window -eq 'previous')
  $none=[ordered]@{ widgetTotal=$widgetTotal; canonicalTotal=$null; sharePct=$null }
  if($isPrev){ $none.window='previous' }
  if(-not $canon -or -not $metric){ return @{ clause=''; scope=$none } }
  if($null -eq $widgetTotal){ return @{ clause=''; scope=$none } }   # no widget total => nothing to compare ([double]$null would read as a 0% subset)
  $mprov = Get-MetricProviderId $metric          # the METRIC's provider, not the widget's - they differ
  if(-not $mprov -or -not $canon.Contains($mprov)){ return @{ clause=''; scope=$none } }
  $pf=$canon[$mprov]
  $mid=[string]$metric.id
  if(-not $pf.metrics -or -not $pf.metrics.Contains($mid)){ return @{ clause=''; scope=$none } }
  $cell=$pf.metrics[$mid]
  $ct=$(if($isPrev){ $cell.previous } else { $cell.current })
  if(-not ($ct -is [double] -or $ct -is [int] -or $ct -is [long] -or $ct -is [decimal])){ return @{ clause=''; scope=$none } }
  if([double]$ct -eq 0){ return @{ clause=''; scope=$none } }          # never divide by it
  if(-not (Test-SameBasis $wUnit $wCurrency $cell.unit $cell.currency)){ return @{ clause=''; scope=$none } }
  $r = [double]$widgetTotal / [double]$ct
  $p = [math]::Round($r*100,0)
  $sc=[ordered]@{ widgetTotal=$widgetTotal; canonicalTotal=$ct; sharePct=$p }
  if($isPrev){ $sc.window='previous' }
  $ml = $(if($isPrev){ "previous-period $mlabel" } else { $mlabel })
  if($r -gt $script:ScopeOverPct){
    return @{ clause=(" - against a widget total " + [math]::Round($r,1) + "x the account $ml"); scope=$sc } }
  if($r -ge $script:ScopeFullPct){ return @{ clause=''; scope=$sc } }
  return @{ clause=(" - within a $p% subset of $pname $ml"); scope=$sc }
}
# EXTR-aPrevPass-1: a breakdown row the extractor added because it exists ONLY in the previous window
# (current = 0 for additive metrics, $null otherwise). Accepts a JSON object or a dictionary.
function Test-PreviousOnlyRow($row){
  if($null -eq $row){ return $false }
  if($row -is [System.Collections.IDictionary]){ return [bool]($row.Contains('previousOnly') -and $row['previousOnly'] -eq $true) }
  $p=$row.PSObject.Properties['previousOnly']
  return [bool]($p -and $p.Value -eq $true)
}
function Get-BreakdownFindings($w,$clientName,$canon){
  $out=[System.Collections.ArrayList]@()
  Resolve-CellKeys $w
  $wdims=@($w.dimensions); if($wdims.Count -eq 0){ return @() }
  $dimFull = (@($wdims) -join ' / ')     # D1: the full cut this widget measures
  $tr=Total-Row $w; if(-not $tr){ return @() }
  $wprov = if($w.providers -and $w.providers.Count -gt 0){ $w.providers[0].id } else { (@($w.metrics)[0].id -split ':')[0] }
  $wcat = Get-Category $wprov
  $pname = if($w.providers -and $w.providers.Count -gt 0 -and $w.providers[0].name){ $w.providers[0].name } else { $wprov }
  $cc=$w.currencyCode; $dimName=$wdims[0]
  $detail=@($w.rows | Where-Object { $_.kind -eq 'data' -and -not (Test-GroupRow (Row-Label $_)) })
  if($detail.Count -eq 0){ return @() }
  # ANOM_CONCENTRATION
  $primary=$null; foreach($m in @($w.metrics)){ if((Get-Direction $m.id) -eq 'higher-better' -and (Test-Additive $m.id)){ $primary=$m; break } }
  $pkey=$null; $plabel=$null; if($primary){ $pkey=Metric-Key $primary; $plabel=Metric-Label $primary }
  if($primary){ $tot=Row-Cur $tr $pkey
    if($tot -and $tot -gt 0){ foreach($r in $detail){ $v=Row-Cur $r $pkey; if($null -ne $v -and ($v/$tot) -ge 0.5){ $sh=[math]::Round(($v/$tot)*100,0)
      $sd = Get-ScopeDisclosure $canon $primary $tot $pname $plabel $primary.unit $cc
      [void]$out.Add([ordered]@{ ruleId='ANOM_CONCENTRATION'; severity='info'; platform=$pname; widget=$dimName; dimension=$dimFull; metricId=[string]$primary.id; scope=$sd.scope; statement="${pname} by ${dimFull}: '$(Row-LabelFull $r)' is $sh% of $plabel ($(Format-Metric $primary.id $primary.unit $v $cc) of $(Format-Metric $primary.id $primary.unit $tot $cc))$($sd.clause)"; evidence=[ordered]@{ share="$sh%" } }); break } } } }
  # ANOM_SEGMENT_DIVERGENCE + NEW/PAUSED (comparison-gated, grain-capped)
  if($primary){
    $ptot=Row-Cur $tr $pkey; $ptotPrev=Row-Cmp $tr $pkey
    # ANLZ-9 D2: one disclosure for every rule below that measures against the primary metric.
    $sdP = Get-ScopeDisclosure $canon $primary $ptot $pname $plabel $primary.unit $cc
    # EXTR-aPrevPass-1: the previous-window disclosure for ANOM_PREVIOUS_ONLY, whose share is of the
    # widget's PREVIOUS total - so the subset it may be is the previous window's, not the current one's.
    $sdPrev = Get-ScopeDisclosure $canon $primary $ptotPrev $pname $plabel $primary.unit $cc 'previous'
    $totDelta=Get-DeltaPct $ptot $ptotPrev
    # EXTR-aPrevPass-1: rows that exist ONLY in the previous window sit inside the previous total and
    # contribute nothing to the current one, so the total's change mixes a change in WHAT IS COUNTED
    # with performance (the incident: 517 of 615.59 previous conversions were an action excluded this
    # period, so total -83.7% made every surviving row "diverge"). Divergence is therefore judged
    # against the total EXCLUDING those rows (previous total minus their previous values), and the
    # statement says so. When that cannot be computed honestly (a previous-only row without a readable
    # previous value, no previous total, or nothing left after the subtraction) divergence is skipped
    # for this widget rather than measured against the polluted total.
    $poRowsF=@($detail | Where-Object { Test-PreviousOnlyRow $_ })
    $totExclPO=$false
    if($poRowsF.Count -gt 0){
      $poSum=0.0; $poOk=($null -ne $ptotPrev)
      foreach($por in $poRowsF){ $pv=Row-Cmp $por $pkey; if($null -eq $pv){ $poOk=$false; break }; $poSum+=[double]$pv }
      $totDelta=$null
      if($poOk){ $adjPrev=[double]$ptotPrev-$poSum; if($adjPrev -gt 0){ $totDelta=Get-DeltaPct $ptot $adjPrev; $totExclPO=$true } }
    }
    $totWord=$(if($totExclPO){ "the $plabel total excluding rows that exist only in the previous period" } else { "the $plabel total" })
    $nNP=0; $nDiv=0
    foreach($r in $detail){
      $rv=Row-Cur $r $pkey; $rp=Row-Cmp $r $pkey
      # EXTR-aPrevPass-1: a row that exists ONLY in the previous window (the extractor's separate
      # previous-period pull found it; the current pull returned no such row). Never capped: each one
      # may be a change in what the total counts (an excluded conversion action), not performance.
      # Checked BEFORE the null-current skip: a previous-only row carries current $null for any metric
      # the extractor's additive mirror (Test-PrevPassAdditive) does not count as additive, and it must
      # never fall through to NEW / PAUSED / divergence either way.
      if(Test-PreviousOnlyRow $r){
        if($null -ne $rp -and $rp -gt 0){
          # Severity on the RAW ratio (round-half-to-even would make 4.6% major and 4.5% info); the
          # share is rounded only for display. No previous total => share unknown => major (fail closed).
          $pratio = if($null -ne $ptotPrev -and $ptotPrev -gt 0){ [double]$rp/[double]$ptotPrev } else { $null }
          $sevPO = if($null -eq $pratio -or $pratio -ge 0.05){ 'major' } else { 'info' }
          $pshare = if($null -ne $pratio){ [math]::Round($pratio*100,0) } else { $null }
          $shareTxt = if($null -eq $pshare){ " - the previous period's $plabel total is not available, so its share of that total is unknown" } elseif($pshare -lt 1){ " - under 1% of the previous period's $plabel" } else { " - $pshare% of the previous period's $plabel" }
          $evPO=[ordered]@{ previous=(Format-Metric $primary.id $primary.unit $rp $cc) }; if($null -ne $pshare -and $pshare -ge 1){ $evPO.previousShare="$pshare%" }
          [void]$out.Add([ordered]@{ ruleId='ANOM_PREVIOUS_ONLY'; severity=$sevPO; platform=$pname; widget=$dimName; dimension=$dimFull; metricId=[string]$primary.id; scope=$sdPrev.scope
            statement="${pname} by ${dimFull}: '$(Row-LabelFull $r)' appears only in the previous period ($plabel $(Format-Metric $primary.id $primary.unit $rp $cc) then, no row this period)$shareTxt$($sdPrev.clause); check whether it was excluded from the $plabel total or stopped, before reading the change in $plabel as performance"
            evidence=$evPO })
        }
        continue
      }
      if($null -eq $rv -or $null -eq $rp){ continue }
      $share=if($ptot -and $ptot -gt 0){ $rv/$ptot } else { 0 }
      if($rv -gt 0 -and $rp -eq 0 -and $share -ge 0.05 -and $nNP -lt 5){ $nNP++
        [void]$out.Add([ordered]@{ ruleId='ANOM_NEW'; severity='info'; platform=$pname; widget=$dimName; dimension=$dimFull; metricId=[string]$primary.id; scope=$sdP.scope; statement="${pname} by ${dimFull}: '$(Row-LabelFull $r)' is new this period ($plabel $(Format-Metric $primary.id $primary.unit $rv $cc), was 0)$($sdP.clause)" }) }
      elseif($rv -eq 0 -and $rp -gt 0 -and $nNP -lt 5){ $nNP++
        [void]$out.Add([ordered]@{ ruleId='ANOM_PAUSED'; severity='major'; platform=$pname; widget=$dimName; dimension=$dimFull; metricId=[string]$primary.id; scope=$sdP.scope; statement="${pname} by ${dimFull}: '$(Row-LabelFull $r)' stopped ($plabel 0 this period, was $(Format-Metric $primary.id $primary.unit $rp $cc))" }) }
      elseif($rv -gt 0 -and $rp -gt 0 -and $share -ge 0.15 -and $null -ne $totDelta -and $nDiv -lt 5){
        $rd=Get-DeltaPct $rv $rp
        if($null -ne $rd){ $diverges=(($rd -gt 0) -ne ($totDelta -gt 0)) -or ([math]::Abs($rd-$totDelta) -ge 50)
          if($diverges){ $nDiv++
            [void]$out.Add([ordered]@{ ruleId='ANOM_SEGMENT_DIVERGENCE'; severity='info'; platform=$pname; widget=$dimName; dimension=$dimFull; metricId=[string]$primary.id; scope=$sdP.scope; statement="${pname} by ${dimFull}: '$(Row-Label $r)' $plabel moved $(Format-Delta $rd) vs $totWord $(Format-Delta $totDelta)"; evidence=[ordered]@{ rowDelta=(Format-Delta $rd); totalDelta=(Format-Delta $totDelta) } }) } } }
    }
  }
  # config-driven effort->result + share-mismatch
  $cfg=$script:RuleCfg[$wcat]
  if($cfg -and $cfg.effort){
    foreach($pair in $cfg.effort){
      $em=Find-Metric $w $pair.e; $rm=Find-Metric $w $pair.r
      if(-not $em -or -not $rm -or $em.id -eq $rm.id){ continue }
      $ekey=Metric-Key $em; $rkey=Metric-Key $rm; $elabel=Metric-Label $em; $rlabel=Metric-Label $rm
      $totE=Row-Cur $tr $ekey; $totR=Row-Cur $tr $rkey
      # ANLZ-9 D2: both pair rules disclose an EFFORT share, so the effort metric owns the denominator.
      $sdE = Get-ScopeDisclosure $canon $em $totE $pname $elabel $em.unit $cc
      if(-not $totE -or $totE -le 0){ continue }
      $nEmpty=0
      foreach($r in $detail){
        $re=Row-Cur $r $ekey; $rr=Row-Cur $r $rkey
        if($null -eq $re){ continue }
        $eShare=$re/$totE
        if($eShare -ge 0.02 -and $rr -eq 0){ if($nEmpty -lt 8){ $nEmpty++
          [void]$out.Add([ordered]@{ ruleId='ANOM_EFFORT_NO_RESULT'; severity='major'; platform=$pname; widget=$dimName; dimension=$dimFull; metricId=[string]$em.id; scope=$sdE.scope; statement="${pname} by ${dimFull}: '$(Row-LabelFull $r)' used $([math]::Round($eShare*100,0))% of $elabel ($(Format-Metric $em.id $em.unit $re $cc)) with 0 $rlabel$($sdE.clause)"; evidence=[ordered]@{ effort=(Format-Metric $em.id $em.unit $re $cc); result='0'; effortShare="$([math]::Round($eShare*100,0))%" } }) } }
        elseif($totR -and $totR -gt 0 -and $null -ne $rr -and $rr -gt 0 -and $eShare -ge 0.10){
          $rShare=$rr/$totR
          if(($eShare/$rShare) -ge 3){ $hint=([string](Row-Label $r)) -match '(?i)awareness|brand|video|launch|opening'; $sev=if($hint){'info'}else{'major'}
            [void]$out.Add([ordered]@{ ruleId='ANOM_SHARE_MISMATCH'; severity=$sev; platform=$pname; widget=$dimName; dimension=$dimFull; metricId=[string]$em.id; scope=$sdE.scope; statement="${pname} by ${dimFull}: '$(Row-Label $r)' is $([math]::Round($eShare*100,0))% of $elabel but only $([math]::Round($rShare*100,1))% of $rlabel$(if($hint){' (looks upper-funnel/awareness)'})"; evidence=[ordered]@{ effortShare="$([math]::Round($eShare*100,0))%"; resultShare="$([math]::Round($rShare*100,1))%" } }) }
        }
      }
    }
  }
  # U10 rule (b): brand-demand-harvest suspects dominating the outcome total (data_gaps.md Tier 1.2).
  if($wcat -eq 'ads' -and $dimName -match '(?i)campaign'){
    # robust display name (@()-wrap so a JSON-collapsed single-provider scalar still yields the name, not the id -
    # keeps this finding's platform == the discovered $platforms[..].name so the $plLabels force-include matches).
    $bpname = if(@($w.providers).Count -gt 0 -and @($w.providers)[0].name){ [string](@($w.providers)[0].name) } else { $pname }
    $btok=Get-BrandTokens $clientName
    $om=Find-Metric $w '(^|:)conversions?$'; if(-not $om){ $om=Find-Metric $w '(^|_)lead|actions::lead' }
    if($om){
      $okey=Metric-Key $om
      $btot=Row-Cur $tr $okey
      if($btot -and $btot -gt 0){
        $bm=[System.Collections.ArrayList]@(); $bsum=0.0; $btk=$null
        foreach($r in $detail){
          $lbl=[string](Row-Label $r)
          $sig=$null
          if(Test-PMaxLabel $lbl){ $sig='pmax' } elseif(Test-BrandLabel $lbl $btok){ $sig='brand-name' }
          if(-not $sig){ continue }
          $v=Row-Cur $r $okey
          if($null -ne $v -and $v -gt 0){
            $bsum+=[double]$v; [void]$bm.Add($lbl)
            if(-not $btk){ $btk=Get-MatchedBrandToken $lbl $btok }
          }
        }
        if(@($bm).Count -gt 0 -and ($bsum/$btot) -ge ($BrandSharePct/100)){
          $bshare="$([math]::Round(($bsum/$btot)*100,0))%"
          $bLbls = if(@($bm).Count -gt 5){ @($bm[0..4]) + @("+$(@($bm).Count-5) more") } else { @($bm) }
          $bconf = if($bsum -lt $SmallN){ 'low' } else { 'normal' }
          $bev=[ordered]@{ campaigns=($bLbls -join '; '); share=$bshare
            matchedTotal=(Format-Metric $om.id $om.unit $bsum $cc); total=(Format-Metric $om.id $om.unit $btot $cc) }
          if($btk){ $bev.brandToken=$btk }
          [void]$out.Add([ordered]@{ ruleId='ANOM_BRAND_BASELINE'; severity='info'; platform=$bpname; widget=$dimName; dimension=$dimFull; confidence=$bconf
            statement="${bpname}: brand-demand-suspect campaigns ($(($bLbls | ForEach-Object { "'$_'" }) -join ', ')) account for $bshare of $($om.name) ($(Format-Metric $om.id $om.unit $bsum $cc) of $(Format-Metric $om.id $om.unit $btot $cc)) - Performance Max / brand-named campaigns harvest existing brand demand, so treat this share as baseline-suspect context, not proof of driven demand"
            evidence=$bev })
        }
      }
    }
  }
  return @($out)
}
# period derivation from extractedAt + dateRange.primary (ignore compareDateRange.period)
# EXTR-aUniformLattice-1: when the extractor PROVED both windows it records them, and the labels become
# the real dates instead of the literals 'current'/'previous'. $periodResolved is meta.periodResolved
# from the extraction; absent on older documents, which keep the derived-or-literal behaviour below.
function Derive-Periods($extractedAt,$dateRange,$periodResolved){
  $out=[ordered]@{ current='current'; previous='previous'; label='current vs previous'; confidence='unconfirmed' }
  if($periodResolved -and $periodResolved.current -and $periodResolved.previous -and $periodResolved.current.start){
    $out.current  = ([string]$periodResolved.current.start  + '..' + [string]$periodResolved.current.end)
    $out.previous = ([string]$periodResolved.previous.start + '..' + [string]$periodResolved.previous.end)
    $out.label    = ($out.current + ' vs ' + $out.previous)
    $out.confidence = 'resolved'
    return $out
  }
  try {
    $anchor=[DateTimeOffset]::Parse($extractedAt).Date
    $p=$dateRange.primary
    if($p -and $p.type -eq 'RELATIVE' -and $p.measure -eq 'quarter'){
      $q=[math]::Floor((($anchor.Month)-1)/3)  # 0..3 for the anchor's own quarter
      # count=-1 => last COMPLETE quarter before anchor
      $curQidx=$q-1; $y=$anchor.Year
      if($curQidx -lt 0){ $curQidx=3; $y-- }
      $prevQidx=$curQidx-1; $py=$y; if($prevQidx -lt 0){ $prevQidx=3; $py-- }
      $out.current="Q$($curQidx+1) $y"; $out.previous="Q$($prevQidx+1) $py"; $out.label="$($out.current) vs $($out.previous)"; $out.confidence='derived'
    }
    elseif($p -and $p.measure){ $out.current="last $($p.measure)"; $out.previous="previous $($p.measure)"; $out.label="$($out.current) vs $($out.previous)"; $out.confidence='derived' }
  } catch {}
  return $out
}
# U8/D-period read-through: facts.meta.period, consumed by U7b #6 (memory/builds/aCrossWidget
# R18 gate 1). A pure COPY of the extractor-persisted resolution -- NO date arithmetic here (resolve
# once, at extraction time, persist as data; the analyzer/model never derives months from a label).
# Null triple (startYm/endYm=$null, calendarAligned=$false) for legacy/unresolved/unrecognized input;
# U7b hard-degrades that to info RECON_TREND_COVERAGE, never major. The YYYY-MM guard uses [0-9] and an
# explicit month range (NOT \d, which admits Unicode digits + months 13-99) so hand-edited garbage
# (e.g. '2026-13', Arabic-Indic digits) cannot reach facts.meta.period. meta.period is ALWAYS present.
function Get-PeriodMeta($dateRange,$resolved){
  $meas='custom'
  if($dateRange -and $dateRange.primary -and $dateRange.primary.measure){ $meas=([string]$dateRange.primary.measure).ToLowerInvariant() }
  $out=[ordered]@{ measure=$meas; startYm=$null; endYm=$null; calendarAligned=$false }
  # EXTR-aUniformLattice-1: v2 widened the resolver's domain (STATIC + month/-1). Both versions carry
  # the same primary SHAPE, so both are readable; an unknown future version is still ignored.
  $rp=$null; if($resolved -and ($resolved.resolverVersion -in @(1,2))){ $rp=$resolved.primary }
  if($rp -and ([string]$rp.startYm -match '^[0-9]{4}-(0[1-9]|1[0-2])$') -and ([string]$rp.endYm -match '^[0-9]{4}-(0[1-9]|1[0-2])$')){
    $out.startYm=[string]$rp.startYm; $out.endYm=[string]$rp.endYm
    $out.calendarAligned=($rp.calendarAligned -eq $true)
  }
  return $out
}
# credential scrub: remove shareKey/shareUrl in place on a parsed doc
function Scrub-Credential($doc){
  if($doc.meta){ 'shareKey','shareUrl' | ForEach-Object { if($doc.meta.PSObject.Properties.Name -contains $_){ $doc.meta.PSObject.Properties.Remove($_) } } }
  return $doc
}
$script:KeyPattern = '(?i)swy\.do/shares/[A-Za-z0-9_-]+|/g/[A-Za-z0-9_-]+/reports/'
function Assert-NoCredential($text){ if($text -match $script:KeyPattern){ throw "CREDENTIAL LEAK: share key/url found in output" } }
# --platform (U2): a major dataGap forcing the report to disclose which platforms were excluded. $null if no
# filter or nothing excluded. Pure so it is unit-testable via -DefineOnly.
function Get-ProviderFilterFinding($providerFilter,$providerInventory){
  # ANLZ-aUniformLattice-7: only non-empty STRINGS count as a filter entry. A bare truthiness test also
  # accepted the empty PSCustomObject that `"providerFilter": {}` deserializes to, so an UNFILTERED report
  # fired this major finding and told the client every platform had been excluded. Verified live
  # 2026-08-05; the extractor now emits `[]`, and this guard also repairs already-archived extractions.
  $pf=@(@($providerFilter) | Where-Object { ($_ -is [string]) -and $_ }); if($pf.Count -eq 0){ return $null }
  $excluded=@(@($providerInventory) | Where-Object { $_ -and ($_ -notin $pf) })
  if($excluded.Count -eq 0){ return $null }
  return [ordered]@{ ruleId='PROVIDER_FILTERED'; severity='major'; statement=("Report limited to platform(s) " + ($pf -join ', ') + "; excluded (not pulled): " + ($excluded -join ', ') + " - this is a partial view of the account.") }
}
# U3: is a TEXT widget a real client note (keep) vs a layout header like "Google Ads" (drop)? Pure.
# $knownNames = provider/section display names to reject as headers. Kept if it looks like commentary:
# a "note/context/change/..." lead, a colon, a year, or >=6 words.
function Test-IsAnnotation($text,$knownNames){
  $t = ([string]$text).Trim()
  if(-not $t){ return $false }
  $tl = $t.ToLower()
  foreach($n in @($knownNames)){ if($n -and ($tl -eq ([string]$n).ToLower())){ return $false } }   # exact header label
  $wc = @($t -split '\s+' | Where-Object { $_ }).Count
  if($wc -lt 3){ return $false }
  if($t -match '(?i)\b(note|notes|context|updated?|change[ds]?|launch\w*|paused?|added|removed|migrat\w*|switch\w*|refresh\w*|test\w*)\b'){ return $true }
  if($t.Contains(':')){ return $true }
  if($t -match '\b(19|20)\d\d\b'){ return $true }
  return ($wc -ge 6)
}
# Per-widget breakdown table for the facts: top-`cap` rows (display-only, tagged), force-including
# any label in $mustLabels (finding-referenced). Row labels via Row-Label (NOT Get-DimLabel).
function Get-Breakdown($w, $cap, $mustLabels){
  if(@($w.dimensions).Count -eq 0){ return $null }
  Resolve-CellKeys $w
  $cc=$w.currencyCode; $wdims=@($w.dimensions); $dimName=$wdims[0]
  $wprov = if($w.providers -and $w.providers.Count -gt 0){ $w.providers[0].id } else { (@($w.metrics)[0].id -split ':')[0] }
  $wcat = Get-Category $wprov
  $mets=@($w.metrics)
  $detail=@($w.rows | Where-Object { $_.kind -eq 'data' -and -not (Test-GroupRow (Row-Label $_)) })
  if($detail.Count -eq 0){ return $null }
  $isTime = ($dimName -match '(?i)day|week|month|date')
  $orderMet=$null
  if($wcat -eq 'ads'){ foreach($m in $mets){ if((Get-MetricPart $m.id) -match '(cost_micros|(^|_)cost$|spend)'){ $orderMet=$m; break } } }
  if(-not $orderMet){ foreach($m in $mets){ if((Get-Direction $m.id) -eq 'higher-better' -and (Test-Additive $m.id)){ $orderMet=$m; break } } }
  if($isTime){ $sorted=@($detail | Sort-Object { [string](Row-Label $_) }) }
  elseif($orderMet){ $omk=Metric-Key $orderMet; $sorted=@($detail | Sort-Object { $v=Row-Cur $_ $omk; if($null -eq $v){0}else{[double]$v} } -Descending) }
  else { $sorted=@($detail) }
  $top=@($sorted | Select-Object -First $cap)
  # ANLZ-aUniformLattice-9 D3: match EITHER label form. Finding statements quote Row-LabelFull, this
  # list is keyed on Row-Label, and matching only one side would silently drop the force-include.
  if($mustLabels){ foreach($r in $sorted){ $lbl=[string](Row-Label $r); $lblF=[string](Row-LabelFull $r)
    if((($mustLabels -contains $lbl) -or ($mustLabels -contains $lblF)) -and -not @($top | Where-Object { [string](Row-Label $_) -eq $lbl })){ $top+=$r } } }
  # ANLZ-aUniformLattice-5 (P4): how many metrics share each DISPLAY NAME in this widget. A collided
  # name is the one case where reading a row cell by name returns the wrong metric's number, so it
  # decides whether valuesById can be trusted for that metric on a schemaVersion-2 document.
  $nameCount=@{}
  foreach($m in $mets){ $nk=[string]$m.name; if($nameCount.ContainsKey($nk)){ $nameCount[$nk]=[int]$nameCount[$nk]+1 } else { $nameCount[$nk]=1 } }
  $rows=@()
  $sawRowKey=$false
  foreach($r in $top){
    $vals=[ordered]@{}
    $valsById=[ordered]@{}
    # EXTR-aPrevPass-1: a row that exists ONLY in the previous window has no current value (the
    # extractor's current 0 is a placeholder, not a measurement), so its cells carry NO current display
    # and NO delta, and hasComparison=$false: "fell 100.0% to 0" must not trace. displayPrevious stays,
    # so "517 in the previous period" still traces as a plain figure.
    $isPO = Test-PreviousOnlyRow $r
    foreach($m in $mets){
      # --- values: display-name keyed, byte-for-byte unchanged ---
      $cur=Row-Cur $r $m.name
      if($isPO){
        $cmpPO=Row-Cmp $r $m.name
        if($null -ne $cmpPO -and -not $vals.Contains([string]$m.name)){ $vals[[string]$m.name]=[ordered]@{ type=(Metric-Type $m.id $m.unit $cc); hasComparison=$false; displayPrevious=(Format-Metric $m.id $m.unit $cmpPO $cc) } }
      }
      elseif($null -ne $cur){
        $cell=[ordered]@{ display=(Format-Metric $m.id $m.unit $cur $cc); type=(Metric-Type $m.id $m.unit $cc) }
        $cmp=Row-Cmp $r $m.name
        if($null -ne $cmp){ $cell.hasComparison=$true; $cell.displayPrevious=(Format-Metric $m.id $m.unit $cmp $cc); $d=Get-DeltaPct $cur $cmp; if($null -ne $d){ $cell.delta=(Format-Delta $d) } } else { $cell.hasComparison=$false }
        # S7: FIRST-wins. The read above always resolves the FIRST holder's cell, while this cell
        # was formatted and typed with the CURRENT metric's id and unit. Last-wins therefore published
        # metric 1's number described as metric N, and `type` is what the closer matches on, so that
        # wrong string was a legitimate tracing candidate. First-wins makes one metric own the whole
        # cell and leaves every key COUNT identical.
        if(-not $vals.Contains([string]$m.name)){ $vals[[string]$m.name]=$cell }
      }
      # --- valuesById: ANLZ-aUniformLattice-8, COLLISIONS ONLY ---
      # A metric whose display name is UNIQUE is already addressable by id without any per-row payload:
      # metricIds[] and metricNames[] are index-aligned, so index -> name -> values[name]. Duplicating
      # every cell to provide that was 41% of the whole facts document and read by nothing. The map is
      # kept ONLY for a collided display name, which is the one case `values` cannot express because its
      # second write overwrites the first.
      #
      # This read is INDEPENDENT of the `values` read above, deliberately. The old code shared one
      # scalar guard on $cur (the display-NAME cell), so when the first colliding metric's column was
      # null the second metric's value was dropped even though its own cellKey resolved -- losing data in
      # exactly the case the map exists for.
      # S8: a BLANK display name is the second case `values` cannot express - Row-Cur on '' resolves
      # nothing, so the metric vanished from the table while metricNames[] and metricIds[] still
      # advertised it, breaking the index-aligned addressing contract above.
      if([int]$nameCount[[string]$m.name] -gt 1 -or [string]::IsNullOrWhiteSpace([string]$m.name)){
        $ck=Metric-Key $m
        # ANLZ-aCandidTally-1 B1: the shipped "no cellKey => OMIT rather than guess" branch is
        # RETIRED. Resolve-CellKeys stamps every metric record before any pass runs, and the stamped
        # key is the extractor's OWN key replayed through the single-sourced Get-UniqKeySeq, not a
        # guess. A collided schemaVersion-2 document therefore GAINS the entries it used to omit.
        if(-not [string]::IsNullOrEmpty($ck)){
          $curById=Row-Cur $r $ck
          if($isPO){
            $cmpPOById=Row-Cmp $r $ck
            if($null -ne $cmpPOById){ $valsById[[string]$m.id]=[ordered]@{ type=(Metric-Type $m.id $m.unit $cc); hasComparison=$false; displayPrevious=(Format-Metric $m.id $m.unit $cmpPOById $cc) } }
          }
          elseif($null -ne $curById){
            $cellById=[ordered]@{ display=(Format-Metric $m.id $m.unit $curById $cc); type=(Metric-Type $m.id $m.unit $cc) }
            $cmpById=Row-Cmp $r $ck
            if($null -ne $cmpById){ $cellById.hasComparison=$true; $cellById.displayPrevious=(Format-Metric $m.id $m.unit $cmpById $cc); $d2=Get-DeltaPct $curById $cmpById; if($null -ne $d2){ $cellById.delta=(Format-Delta $d2) } } else { $cellById.hasComparison=$false }
            $valsById[[string]$m.id]=$cellById
          }
        }
      }
    }
    $rowOut=[ordered]@{ label=[string](Row-Label $r); values=$vals; valuesById=$valsById }
    if($isPO){ $rowOut.previousOnly=$true }
    # OMITTED, never null: an absent key means "this document predates row keys", which is different
    # from "this row has no key".
    if($r.PSObject.Properties['rowKey'] -and $r.rowKey){ $rowOut.rowKey=[string]$r.rowKey; $sawRowKey=$true }
    $rows+=$rowOut
  }
  # Derived from the EMITTED rows, not from meta.schemaVersion: Get-Breakdown never receives the
  # document, and under -DefineOnly (how every unit test calls it) no $doc exists to read.
  # EXTR-aPrevPass-1: rowCount and shown count CURRENT rows only (shown == rowCount still means "every
  # current row is here"); previous-only rows are counted apart, so rows[] holds shown +
  # previousOnlyShown entries. A consumer that needs rows.Count == rowCount refuses such a widget.
  # Both counts are emitted ONLY when the widget has previous-only rows (beside `shown`), so every other
  # breakdown keeps its pinned key order.
  $nPO=@($detail | Where-Object { Test-PreviousOnlyRow $_ }).Count
  $nCur=$detail.Count-$nPO
  $nPOShown=@($rows | Where-Object { $_.Contains('previousOnly') }).Count
  $nShown=$rows.Count-$nPOShown
  $out=[ordered]@{ widgetId=$w.id; dimensions=$wdims; metricNames=@($mets|ForEach-Object{ Metric-Label $_ }); metricIds=@($mets|ForEach-Object{[string]$_.id}); rowCount=$nCur; shown=$nShown; rowKeyBasis=$(if($sawRowKey){'extractor'}else{'absent'}); valuesByIdScope=$(if(@($mets).Count -gt 0){'collisions-and-blank-names'}else{'none'}); rows=$rows }
  if($nCur -gt $nShown){ $out.note="showing top $nShown of $nCur rows" }
  if($nPO -gt 0){
    $out.Insert(6,'previousOnlyRows',$nPO); $out.Insert(7,'previousOnlyShown',$nPOShown)
    $poNote="$nPOShown of $nPO row(s) that exist only in the previous period shown (previousOnly: no current value, no delta)"
    $out.note=$(if($out.Contains('note')){ $out.note + '; ' + $poNote } else { $poNote })
  }
  return $out
}

function Format-Money($val,$currency){ if($null -eq $val){ return $null }; $sym=if($currency -and $script:CurSym[$currency]){ $script:CurSym[$currency] } elseif($currency){ "$currency " } else { '$' }; return ("{0}{1:N2}" -f $sym,$val) }
# Time-series derived metrics + pacing for a time-dimension widget. Derived = ONLY metrics with no
# native equivalent (in practice CPL / cost-per-conv), category-gated. Pacing exposes the ordered series.
function Get-TimeSeries($w){
  Resolve-CellKeys $w
  $wdims=@($w.dimensions); if($wdims.Count -eq 0){ return $null }
  $dimName=$wdims[0]
  if($dimName -notmatch '(?i)^(day|week|month|date)$'){ return $null }
  $cc=$w.currencyCode
  $wprov = if($w.providers -and $w.providers.Count -gt 0){ $w.providers[0].id } else { (@($w.metrics)[0].id -split ':')[0] }
  $wcat = Get-Category $wprov
  $detail=@($w.rows | Where-Object { $_.kind -eq 'data' -and -not (Test-GroupRow (Row-Label $_)) })
  if($detail.Count -lt 2){ return $null }
  $labels=@($detail | ForEach-Object { [string](Row-Label $_) })
  $orderConf = if(@($labels | Where-Object { $_ -notmatch '^\d{4}-\d{2}(-\d{2})?$|^\d{6}$' }).Count -eq 0){ 'confirmed' } else { 'unconfirmed' }
  $sorted=@($detail | Sort-Object { [string](Row-Label $_) })
  # derived defs: only NON-native, category-gated to ads/ecommerce
  $derivedDefs=@()
  if($wcat -eq 'ads' -or $wcat -eq 'ecommerce'){
    $money=Find-Metric $w '(cost_micros|(^|_)cost$|spend|revenue)'
    $leadM=Find-Metric $w '(^|_)lead|actions::lead'
    $convM=Find-Metric $w '(^|:)conversions$'
    if($money -and $leadM -and -not (Find-Metric $w 'cost_per.*lead|costperactiontype::lead')){ $derivedDefs+=@{name='CPL'; num=$money; den=$leadM} }
    if($money -and $convM -and -not (Find-Metric $w 'cost_per_conversion')){ $derivedDefs+=@{name='cost/conv'; num=$money; den=$convM} }
  }
  $buckets=@()
  foreach($r in $sorted){
    $b=[ordered]@{ label=[string](Row-Label $r) }
    if($derivedDefs.Count -gt 0){
      $der=[ordered]@{}; $gaps=@()
      foreach($dd in $derivedDefs){
        $numv=Row-Cur $r (Metric-Key $dd.num); $denv=Row-Cur $r (Metric-Key $dd.den)
        if($null -eq $numv){ continue }
        if($null -eq $denv -or $denv -eq 0){ $der[$dd.name]=$null; $gaps+="$($dd.name): 0 $($dd.den.name)"; continue }
        $numBase = if($dd.num.unit -eq 'micros'){ [double]$numv/1e6 } else { [double]$numv }   # denominator RAW
        $der[$dd.name] = Format-Money ($numBase/[double]$denv) $cc
      }
      if($der.Count -gt 0){ $b.derived=$der }
      if($gaps.Count -gt 0){ $b.derivedGaps=$gaps }
    }
    $buckets+=$b
  }
  # pacing on the primary (higher-better additive, else money, else first)
  $primary=$null; foreach($m in @($w.metrics)){ if((Get-Direction $m.id) -eq 'higher-better' -and (Test-Additive $m.id)){ $primary=$m; break } }
  if(-not $primary){ foreach($m in @($w.metrics)){ if((Get-MetricPart $m.id) -match '(cost_micros|(^|_)cost$|spend|revenue)'){ $primary=$m; break } } }
  if(-not $primary -and @($w.metrics).Count -gt 0){ $primary=@($w.metrics)[0] }
  $out=[ordered]@{ widgetId=$w.id; dimension=$dimName; buckets=$buckets }
  if($primary){
    $pkey=Metric-Key $primary
    $seq=@(); foreach($r in $sorted){ $v=Row-Cur $r $pkey; $seq+=[ordered]@{ label=[string](Row-Label $r); display=(Format-Metric $primary.id $primary.unit $v $cc) } }
    $nn=@($sorted | ForEach-Object { Row-Cur $_ $pkey } | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
    $pacing=[ordered]@{ metric=$primary.name; series=$seq; orderConfidence=$orderConf }
    if($nn.Count -ge 2){
      $firstV=Row-Cur $sorted[0] $primary.name; $lastV=Row-Cur $sorted[-1] $primary.name
      $mn=($nn|Measure-Object -Minimum).Minimum; $mx=($nn|Measure-Object -Maximum).Maximum
      if($mn -gt 0){ $pacing.maxVsMinRatio=("{0:N1}x" -f ($mx/$mn)) }
      $net=Get-DeltaPct $lastV $firstV
      if($null -ne $net){ $pacing.netChange=(Format-Delta $net); $pacing.trend = if($net -gt 5){'rising'}elseif($net -lt -5){'declining'}else{'flat'} }
    }
    $out.pacing=$pacing
  }
  return $out
}

# ============================ U7a: cross-widget reconciliation helpers + checks ============================
# Summable = a count/total that legitimately adds across partition rows. Ratios/rates/averages/dedup/per-X
# are NOT summable. (R4; distinct from Test-Additive on purpose - the {users,value} divergence is intentional:
# Test-Additive treats a bare 'value' as additive for DISC/concentration, while Test-Summable requires an
# explicit *_value/revenue and rejects GA4 users; do NOT "unify" them without a green-count audit.)
function Test-Summable($id){
  $p = Get-MetricPart $id
  if($p -match 'per[_a-z]'){ return $false }                                                # screenPageViewsPerSession, value_per_conversion
  if($p -match 'reach|frequency|unique|users?$|ctr|_rate$|rate$|average|avg|position|rank|roas|aov|cpc|cpm|cpa|cpl|share|score|cost_per|costper|(^|_)ratio$'){ return $false }
  if($p -match 'impression|click|conversion|lead|spend|cost_micros|(^|_)cost$|session|order|send|open|revenue|(^|_)call|phone_call|amount_spent|conversions?_value|conversion_value|purchase|bounce'){ return $true }
  return $false
}
# R5: two figures share a basis iff identical unit AND identical currency (null-safe equality).
function Test-SameBasis($ua,$ca,$ub,$cb){ return (($ua -eq $ub) -and ($ca -eq $cb)) }
# ===================== ANLZ-aUniformLattice-3 (P2): declared aggregation semantics =====================
# ONE declared class per metric, so the reduce reads a single answer instead of re-deriving it from
# three predicates that deliberately disagree. Composition only: every branch delegates to a shipped
# predicate, or applies a veto term copied verbatim from one. The vetoes exist because review MEASURED
# the naive ladder getting four real ids wrong -- see the sub-spec's D1 for each id and its evidence.
function Get-AggregationClass($metricId,$unit){
  if($null -eq $metricId -or [string]::IsNullOrEmpty([string]$metricId)){ return 'unknown' }
  $p = Get-MetricPart $metricId
  # V1: a target_* metric is a bid SETTING, not a measurement. Get-RatioSpec claims target_roas and
  # target_cpa, so without this veto a bid setting would be classed as a derivable measurement.
  # Same guard shape Test-ValueMetricId already applies first, and for the same reason.
  if($p -match '(^|_)target'){ return 'account-asis' }
  # R1 runs BEFORE the per-X veto, not after: `cost_per_conversion` and `cost_per_lead` both contain
  # `per_` while being exactly the ratios Get-RatioSpec can recompute. Vetoing first would demote a
  # derivable ratio to as-reported. Measured: the veto-first order misclassified cost_per_conversion.
  if(Get-RatioSpec $metricId){ return 'ratio-recompute' }
  # V2: Test-Summable's OWN first guard, applied to whatever R1 could NOT name. R2 copies terms from
  # the middle of the same denylist, so the per-X guard has to run here or value_per_conversion reads
  # as a deduplicated count.
  if($p -match 'per[_a-z]'){ return 'account-asis' }
  # V3: Test-Summable's allowlist matches SUBSTRINGS -- return_on_ad_spend contains 'spend' and so
  # returns true, while its denylist and Get-RatioSpec both test only the bare token 'roas'.
  if($p -match 'return_on_ad_spend'){ return 'account-asis' }
  # R2: lifted verbatim from Test-Summable's denylist. A deduplicated count is not merely unsummable;
  # the reduce must tell "no derivation exists" apart from "a recompute exists".
  if($p -match 'reach|frequency|unique|users?$'){ return 'dedup-nonsummable' }
  # R3: delegate the rate/share/ratio family to the shipped unit-aware classifier rather than inventing
  # one. This is the only reader of $unit: a 'fraction' unit resolves to 'percent'.
  $mt = Metric-Type $metricId $unit $null
  if($mt -eq 'percent' -or $mt -eq 'ratio'){ return 'account-asis' }
  if(Test-Summable $metricId){ return 'sum' }
  return 'unknown'   # metadata only -- RANK decides whether a cell carries a value, never the class
}
# Per-metric basis version. MOVED here from Update-SwydoLedger.ps1 (which dot-sources this file) so
# exactly one definition exists: the hash keys every ledger cell, and a second copy could drift and
# silently re-key the whole ledger. U6's deferred-work contract makes a single shared define-only
# helper a precondition for bringing basisVersion into report facts.
function Get-BasisVersion($metricId,$unit,$currency){
  $u = if($null -eq $unit){ '~' } else { [string]$unit }
  $c = if($null -eq $currency){ '~' } else { [string]$currency }
  $s = ([string]$metricId) + ([char]0x1F) + $u + ([char]0x1F) + $c
  $sha=[Security.Cryptography.SHA256]::Create()
  try { $bytes=$sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($s)) } finally { $sha.Dispose() }
  $sb=New-Object Text.StringBuilder
  foreach($b in $bytes){ [void]$sb.Append($b.ToString('x2')) }   # 'x2' = culture-invariant lowercase hex
  return $sb.ToString().Substring(0,12)
}
# The basis tuple a matrix cell carries: one place to build it, one place to compare two.
function Get-CellBasis($metricId,$unit,$currencyCode){
  return [ordered]@{ unit=$unit; currencyCode=$currencyCode; basisVersion=(Get-BasisVersion $metricId $unit $currencyCode) }
}
# R16: a known-disjoint (partition) dimension where each row is a distinct bucket, so detail sums are
# legitimately additive. Only these authorize the #4 major; overlap dims (action_type, ...) stay info.
function Test-PartitionDim($dim){
  if($null -eq $dim){ return $false }
  $d = ([string]$dim).ToLowerInvariant() -replace '[^a-z0-9]',''
  return [bool]($d -match 'campaign|adgroup|adset|keyword|searchterm|date|day|week|month|landingpage|pagepath|country|region|device|channel|sourcemedium')
}
# R20: ratio spec for #3. $null for a non-ratio id. Numerators are role-pinned (cost-only for cost ratios,
# value-only for roas/aov) so an ambiguous (money) regex can't mis-pair. numPat/denPat are metric-part regexes.
function Get-RatioSpec($id){
  $p = Get-MetricPart $id
  $cost = 'cost_micros|(^|_)cost$|spend|amount_spent'
  $val  = 'conversions?_value|conversion_value|revenue|(^|_)value$'
  # link-basis CTR (ctrLink, inline_link_click_ctr, ...) matched BEFORE plain ctr so it is not treated as an
  # all-CTR and mis-paired against total clicks (R20).
  if($p -match 'ctrlink|link.*ctr|ctr.*link'){         return [ordered]@{ kind='ctr-link'; numPat='link_click'; numRole='link'; denPat='impression'; scale=1; resultKind='percent' } }
  if($p -match '(^|_)ctr$'){                            return [ordered]@{ kind='ctr'; numPat='(^|_)clicks?$'; numRole='all'; denPat='impression'; scale=1; resultKind='percent' } }
  if($p -match 'average_cpm|(^|_)cpm$'){                return [ordered]@{ kind='cpm'; numPat=$cost; numRole='cost'; denPat='impression'; scale=1000; resultKind='currency' } }
  if($p -match 'average_cpc|(^|_)cpc$'){                return [ordered]@{ kind='cpc'; numPat=$cost; numRole='cost'; denPat='(^|_)clicks?$'; scale=1; resultKind='currency' } }
  if($p -match 'cost_per.*lead|(^|_)cpl$'){            return [ordered]@{ kind='cpl'; numPat=$cost; numRole='cost'; denPat='(^|_)lead'; scale=1; resultKind='currency' } }
  # NB: costPerActionType::<action> is deliberately NOT reconciled here. Its denominator is the <action> count
  # (link_click, video_view, ...), NOT conversions; the spec table (R20 line 186) blanket-maps it to conversions,
  # but that recomputes an unrelated ratio and produced false findings (incl. a false DISC_RATIO_UNIT major when
  # link_clicks >> conversions). Only the unambiguous google cost_per_conversion / cpa is reconciled.
  if($p -match 'cost_per_conversion|(^|_)cpa$'){        return [ordered]@{ kind='cpa'; numPat=$cost; numRole='cost'; denPat='(^|:)conversions?$'; scale=1; resultKind='currency' } }
  if($p -match 'conversion_rate|conv_rate|(^|_)cvr$'){ return [ordered]@{ kind='cvr'; numPat='(^|:)conversions?$'; numRole='conv'; denPat='(^|_)clicks?$|session'; scale=1; resultKind='percent' } }
  if($p -match 'roas'){                                 return [ordered]@{ kind='roas'; numPat=$val; numRole='value'; denPat='cost_micros|(^|_)cost$|spend'; scale=1; resultKind='ratio' } }
  if($p -match 'aov|average_order_value'){             return [ordered]@{ kind='aov'; numPat=$val; numRole='value'; denPat='order'; scale=1; resultKind='currency' } }
  return $null
}
# Check #3: validate a natively-reported ratio against its total-row components as ratio-of-totals. Reported-unit
# gated (R13); component-disambiguated (R20); resultKind-driven display (R19). Major ONLY on a confirmed-unit
# ~1e6 signature (a genuine provider arithmetic error); same-basis mismatch is info.
function Get-RatioReconFindings($w,$periods){
  $out=[System.Collections.ArrayList]@()
  Resolve-CellKeys $w
  $tr = Total-Row $w; if(-not $tr){ return @() }   # no total row (incl. time-dimensioned native ratio) => skip
  $cc = $w.currencyCode
  $prov = Get-WidgetProvider $w
  $pname = if($w.providers -and @($w.providers).Count -gt 0 -and $w.providers[0].name){ $w.providers[0].name } else { $prov }
  foreach($rm in @($w.metrics)){
    $spec = Get-RatioSpec $rm.id; if(-not $spec){ continue }
    $rk = $spec.resultKind
    # R13 reported-unit gate: skip unless the reported ratio's OWN unit is confirmed & resultKind-consistent
    $unitOk = $false
    if($rk -eq 'percent'){ $unitOk = ($rm.unit -eq 'fraction') }
    elseif($rk -eq 'currency'){ $unitOk = ($rm.unit -eq 'micros') }
    elseif($rk -eq 'ratio'){ $unitOk = ($null -ne (Row-Cur $tr (Metric-Key $rm))) }   # roas: numeric reported cell (unit null OK)
    if(-not $unitOk){ continue }
    # components via R20; ambiguity (multiple same-role candidates) => skip
    $numCands=@(@($w.metrics) | Where-Object { (Get-MetricPart $_.id) -match $spec.numPat })
    $denCands=@(@($w.metrics) | Where-Object { (Get-MetricPart $_.id) -match $spec.denPat })
    if($numCands.Count -ne 1 -or $denCands.Count -ne 1){ continue }
    $num=$numCands[0]; $den=$denCands[0]
    if($num.id -eq $rm.id -or $den.id -eq $rm.id -or $num.id -eq $den.id){ continue }
    # R20 role-qualifier agreement: an unqualified (all) ratio pairs only with an unqualified numerator; a link
    # ratio only with a link-qualified numerator. Stops an all-CTR mis-recomputing against link_clicks (or a
    # link-CTR against total clicks) when the correctly-qualified sibling metric is absent from the widget.
    $numIsLink = ((Get-MetricPart $num.id) -match 'link')
    if($spec.numRole -eq 'all' -and $numIsLink){ continue }
    if($spec.numRole -eq 'link' -and -not $numIsLink){ continue }
    # money/value components must have a CONFIRMED (non-null) unit before any unit-signature eval (R20)
    if($null -eq $num.unit -and ($num.id -match '(?i)cost|spend|revenue|value|amount_spent')){ continue }
    if((Test-Money $den.id $den.unit $cc) -and $null -eq $den.unit){ continue }
    $numv=Row-Cur $tr (Metric-Key $num); $denv=Row-Cur $tr (Metric-Key $den); $repv=Row-Cur $tr (Metric-Key $rm)
    if($null -eq $numv -or $null -eq $denv -or $null -eq $repv -or $denv -eq 0){ continue }
    $numBase = if($num.unit -eq 'micros'){ [double]$numv/1e6 } else { [double]$numv }
    $denBase = if($den.unit -eq 'micros'){ [double]$denv/1e6 } else { [double]$denv }
    if($denBase -eq 0){ continue }
    $recomputedBase = ($numBase/$denBase) * $spec.scale
    $reportedBase = if($rm.unit -eq 'micros'){ [double]$repv/1e6 } else { [double]$repv }
    if($recomputedBase -eq 0){ continue }
    $r = $reportedBase / $recomputedBase
    $dispReported = Format-Metric $rm.id $rm.unit $repv $cc
    $dispRecomputed = switch($rk){
      'currency' { Format-Money $recomputedBase $cc }
      'percent'  { Format-Metric $rm.id 'fraction' $recomputedBase $cc }
      default    { Format-Metric $rm.id $rm.unit $recomputedBase $cc }   # ratio -> same formatter as the reported cell (R3/R19; no hand-rolled numbers)
    }
    $dispNum = Format-Metric $num.id $num.unit $numv $cc
    $dispDen = Format-Metric $den.id $den.unit $denv $cc
    $unitSig = (($r -ge 1e5 -and $r -le 1e7) -or ((1/$r) -ge 1e5 -and (1/$r) -le 1e7))
    if($unitSig){
      [void]$out.Add([ordered]@{ ruleId='DISC_RATIO_UNIT'; severity='major'; platform=$pname; metric=$rm.name; widgetId=$w.id
        statement="$pname '$($rm.name)' reported $dispReported but the $($spec.kind) of the total-row components is $dispRecomputed (micros-not-divided: reported ratio ~1e6x its components)"
        evidence=[ordered]@{ reported=$dispReported; recomputed=$dispRecomputed; components="$dispNum / $dispDen" } })
    } else {
      $ulp=[math]::Max((Get-MetricUlp $rm.id $rm.unit $cc $reportedBase),(Get-MetricUlp $rm.id $rm.unit $cc $recomputedBase))
      if([math]::Abs($reportedBase-$recomputedBase) -gt (2*$ulp)){
        [void]$out.Add([ordered]@{ ruleId='DISC_RATIO_RECOMPUTE'; severity='info'; platform=$pname; metric=$rm.name; widgetId=$w.id
          statement="$pname '$($rm.name)' reported $dispReported but the $($spec.kind) of the total-row components is $dispRecomputed (provider ratio basis differs: filtered denominator or average-of-ratios)"
          evidence=[ordered]@{ reported=$dispReported; recomputed=$dispRecomputed; components="$dispNum / $dispDen" } })
      }
    }
  }
  return @($out)
}
# Check #4: within one dimensioned widget with an explicit total row, Sum(detail) ~= total. Over-sum on a
# partition dim (R16) is a major double-count; over-sum on an overlap/multi-dim is info; under-sum is an honest
# (other) remainder. Tolerance scales with row count (R15). Summable metrics only (R4).
function Get-DetailSumFindings($w,$periods){
  $out=[System.Collections.ArrayList]@()
  Resolve-CellKeys $w
  $dims=@($w.dimensions | Where-Object {$_}); if($dims.Count -eq 0){ return @() }
  $tr=Total-Row $w; if(-not $tr){ return @() }
  $cc=$w.currencyCode
  $prov=Get-WidgetProvider $w
  $pname=if($w.providers -and @($w.providers).Count -gt 0 -and $w.providers[0].name){ $w.providers[0].name } else { $prov }
  $detail=@($w.rows | Where-Object { $_.kind -eq 'data' -and -not (Test-GroupRow (Row-Label $_)) })
  if($detail.Count -eq 0){ return @() }
  $isPartition = (($dims.Count -eq 1) -and (Test-PartitionDim $dims[0]))
  foreach($m in @($w.metrics)){
    if(-not (Test-Summable $m.id)){ continue }
    $mkey=Metric-Key $m; $mlabel=Metric-Label $m
    $totalRaw=Row-Cur $tr $mkey; if($null -eq $totalRaw){ continue }
    $sumRaw=0.0; $k=0; $any=$false
    foreach($rr in $detail){ $v=Row-Cur $rr $mkey; if($null -ne $v){ $sumRaw += [double]$v; $k++; $any=$true } }
    if(-not $any){ continue }
    $totalBase = if($m.unit -eq 'micros'){ [double]$totalRaw/1e6 } else { [double]$totalRaw }
    $sumBase   = if($m.unit -eq 'micros'){ $sumRaw/1e6 } else { $sumRaw }
    $ulp=[math]::Max((Get-MetricUlp $m.id $m.unit $cc $sumBase),(Get-MetricUlp $m.id $m.unit $cc $totalBase))
    $tol=[math]::Max(2,$k) * $ulp
    $dispSum=Format-Metric $m.id $m.unit $sumRaw $cc
    $dispTotal=Format-Metric $m.id $m.unit $totalRaw $cc
    if(($sumBase - $totalBase) -gt $tol){
      if($isPartition){
        [void]$out.Add([ordered]@{ ruleId='DISC_DETAIL_EXCEEDS_TOTAL'; severity='major'; platform=$pname; metric=$mlabel; widgetId=$w.id
          statement="$pname '$mlabel' detail rows sum to $dispSum, exceeding the widget total $dispTotal on the '$($dims[0])' partition - possible duplicated/double-counted rows"
          evidence=[ordered]@{ shownSum=$dispSum; total=$dispTotal } })
      } else {
        [void]$out.Add([ordered]@{ ruleId='RECON_ROW_OVERSUM'; severity='info'; platform=$pname; metric=$mlabel; widgetId=$w.id
          statement="$pname '$mlabel' listed rows sum to $dispSum, above the widget total $dispTotal; the '$($dims[0])' dimension may double-count (overlapping/multi-attribution values)"
          evidence=[ordered]@{ shownSum=$dispSum; total=$dispTotal } })
      }
    }
    elseif(($totalBase - $sumBase) -gt $tol){
      $remainderRaw=[double]$totalRaw - $sumRaw
      if($remainderRaw -ge 0){
        $dispOther=Format-Metric $m.id $m.unit $remainderRaw $cc
        [void]$out.Add([ordered]@{ ruleId='RECON_ROW_REMAINDER'; severity='info'; platform=$pname; metric=$mlabel; widgetId=$w.id
          statement="$pname '$mlabel': listed rows sum to $dispSum of a $dispTotal total; $dispOther is in unshown rows (other)"
          evidence=[ordered]@{ total=$dispTotal; shownSum=$dispSum; other=$dispOther } })
      }
    }
  }
  return @($out)
}
# Check #5: a dimensioned slice total exceeding a MEASURED account KPI. Info only (R17): filtered KPI cards and
# per-widget date ranges make "subset exceeds whole" legitimately possible and undetectable from schema v2. The
# account KPI is found by scanning ALL non-blended zero-dim data widgets of the same provider (not the doc-order
# headline winner); ambiguous ceiling => skip. Summable metrics only (ratio/dedup slices can exceed the account).
function Get-SliceAccountFindings($w,$dataWidgets,$periods){
  $out=[System.Collections.ArrayList]@()
  Resolve-CellKeys $w
  $dims=@($w.dimensions | Where-Object {$_}); if($dims.Count -eq 0){ return @() }
  $tr=Total-Row $w; if(-not $tr){ return @() }
  $cc=$w.currencyCode
  $prov=Get-WidgetProvider $w
  $pname=if($w.providers -and @($w.providers).Count -gt 0 -and $w.providers[0].name){ $w.providers[0].name } else { $prov }
  foreach($m in @($w.metrics)){
    if(-not (Test-Summable $m.id)){ continue }
    $sliceRaw=Row-Cur $tr (Metric-Key $m); if($null -eq $sliceRaw){ continue }
    $kpiCands=@()
    foreach($ow in @($dataWidgets)){
      if(Test-Blended $ow){ continue }
      if(@($ow.dimensions | Where-Object {$_}).Count -ne 0){ continue }   # zero-dim account KPI only
      if((Get-WidgetProvider $ow) -ne $prov){ continue }
      $otr=Total-Row $ow; if(-not $otr){ continue }
      $om=@(@($ow.metrics) | Where-Object { $_.id -eq $m.id }); if($om.Count -eq 0){ continue }
      Resolve-CellKeys $ow   # $om[0] belongs to $ow, not to $w - it needs ITS widget's key space
      $ov=Row-Cur $otr (Metric-Key $om[0]); if($null -eq $ov){ continue }
      $kpiCands += @{ unit=$om[0].unit; currency=$ow.currencyCode; value=[double]$ov }
    }
    if($kpiCands.Count -eq 0){ continue }
    $uniqVals=@($kpiCands | ForEach-Object { $_.value } | Sort-Object -Unique)
    if($uniqVals.Count -gt 1){ continue }   # ambiguous ceiling
    $kpi=$kpiCands[0]
    if(-not (Test-SameBasis $m.unit $cc $kpi.unit $kpi.currency)){ continue }
    $sliceBase = if($m.unit -eq 'micros'){ [double]$sliceRaw/1e6 } else { [double]$sliceRaw }
    $kpiBase   = if($kpi.unit -eq 'micros'){ $kpi.value/1e6 } else { $kpi.value }
    $ulp=[math]::Max((Get-MetricUlp $m.id $m.unit $cc $sliceBase),(Get-MetricUlp $m.id $kpi.unit $kpi.currency $kpiBase))
    if(($sliceBase - $kpiBase) -gt (2*$ulp)){
      $dispSlice=Format-Metric $m.id $m.unit $sliceRaw $cc
      $dispKpi=Format-Metric $m.id $kpi.unit $kpi.value $kpi.currency
      [void]$out.Add([ordered]@{ ruleId='RECON_SLICE_OVER_ACCOUNT'; severity='info'; platform=$pname; metric=(Metric-Label $m); widgetId=$w.id
        statement="$pname '$(Metric-Label $m)' slice total $dispSlice exceeds the measured account KPI $dispKpi (dimension '$($dims[0])')"
        evidence=[ordered]@{ slice=$dispSlice; account=$dispKpi; dimension=$dims[0]; note='slice exceeds measured account KPI; if the KPI card is filtered or the table spans a different period this is expected' } })
    }
  }
  return @($out)
}

# ===================== ANLZ-aUniformLattice-4 (P3): the uniform per-platform matrix =====================
# platforms[].metrics{} is a TOTAL map: every observed (platform, metricId) pair gets exactly one cell,
# carrying either a value with full provenance or one reason token explaining its absence. It is a
# SIBLING of headline{}, which stays byte-identical -- that is what keeps Analyze-SwydoTrend's gate 2c
# and the closer's existing index working untouched.

# D2: the single definition of a widget that may contribute a VALUE. Blended binds at EVERY rank (U6 D6,
# U7 R6, U9 D1), not just where a sum would happen. There is deliberately no -Platform test: that filter
# runs at EXTRACTION, so every widget reaching the analyzer already passed it.
function Test-MatrixEligible($w){
  if([string]$w.kind -ne 'data'){ return $false }
  if(Test-Blended $w){ return $false }
  if($w.sectionHidden -eq $true){ return $false }   # absent on schemaVersion 2 => visible
  return $true
}
# The metric's OWN provider, never the widget's. Get-WidgetProvider falls back to the FIRST metric's
# prefix, so on a mixed-prefix widget it files every metric under one provider; the key space files each
# under its own. The matrix follows the key space so the group key and the key space are one function.
function Get-MetricProviderId($m){
  if($m.PSObject.Properties['providerId'] -and $m.providerId){ return [string]$m.providerId }
  return (([string]$m.id -split ':')[0])
}
# D3: every candidate contribution, metric-level. A widget that DECLARES a metric but whose total row
# has no cell for it -- or whose cell is a non-numeric echo object -- is NOT a contribution: those are
# the same two guards the headline applies, and without them a structurally-ranked widget could win and
# then supply nothing.
function Get-MatrixContributions($dataWidgets){
  $out=@(); $idx=-1
  foreach($w in @($dataWidgets)){
    Resolve-CellKeys $w
    $idx=$idx+1
    $docIdx=$idx
    if($w.PSObject.Properties['documentIndex'] -and $null -ne $w.documentIndex){ $docIdx=[int]$w.documentIndex }
    $eligible = Test-MatrixEligible $w
    $dims=@($w.dimensions | Where-Object {$_})
    $isKpi=($dims.Count -eq 0)
    $tr=$null
    if($eligible){ $tr = Total-Row $w }
    foreach($m in @($w.metrics)){
      $prov = Get-MetricProviderId $m
      if(-not $prov){ continue }
      $rec=[ordered]@{
        providerId=$prov; metricId=[string]$m.id; metric=$m; widgetId=[string]$w.id; documentIndex=$docIdx
        eligible=[bool]$eligible; blended=[bool](Test-Blended $w); hidden=[bool]($w.sectionHidden -eq $true)
        dimensioned=[bool](-not $isKpi); dims=$dims; hasTotalRow=[bool]($null -ne $tr)
        rank=0; cell=$null; currencyCode=$w.currencyCode; ord=0
      }
      if($eligible -and $tr){
        $c = $tr.metrics.$(Metric-Key $m)   # S5: by RESOLVED key; a borrowed cell used to rank and
        # publish here with no reason token, which reads as a fully provenanced measured value.
        if($c -and ($c.current -is [double] -or $c.current -is [int] -or $c.current -is [long] -or $c.current -is [decimal])){
          $rec.cell=$c
          $rec.rank=$(if($isKpi){1}else{2})
        }
      }
      $out += ,$rec
    }
  }
  return ,@($out)
}
# The ordered, exhaustive reason ladder. First matching rung wins; the last rung cannot fail.
function Get-MatrixReason($group,$aggClass){
  $g=@($group)
  if(@($g | Where-Object { -not $_.blended }).Count -eq 0){ return 'blended-undecomposable' }
  $nonBlended=@($g | Where-Object { -not $_.blended })
  if(@($nonBlended | Where-Object { -not $_.hidden }).Count -eq 0){ return 'hidden-section' }
  # A widget ranked structurally (eligible, had a total row) but supplied no usable cell.
  if(@($g | Where-Object { $_.eligible -and $_.hasTotalRow }).Count -gt 0){ return 'no-usable-cell' }
  if($aggClass -eq 'dedup-nonsummable' -or $aggClass -eq 'account-asis'){ return 'not-summable' }
  if(@($g | Where-Object { $_.eligible -and $_.dimensioned -and -not $_.hasTotalRow }).Count -gt 0){ return 'incomplete-rows' }
  if(@($g | Where-Object { $_.eligible }).Count -gt 0){ return 'no-total' }
  return 'unclassified'   # total fallback: unreachable by construction, present so the reduce is provably total
}
# D3: reduce one (providerId, metricId) group to exactly one cell.
function Reduce-MatrixCell($group,$periods,$coverageBasis){
  $g=@($group)
  if($g.Count -eq 0){ return $null }
  $first=$g[0]; $m=$first.metric
  $observedOn=@(@($g | ForEach-Object { $_.widgetId }) | Select-Object -Unique)
  # A THIRD sort key: PS 5.1's Sort-Object is not stable, so two contributions with equal (rank,
  # documentIndex) -- which one widget declaring the same metric id twice produces -- would otherwise
  # pick an arbitrary winner that can differ between runs on identical input.
  $ci=-1
  foreach($gc in $g){ $ci=$ci+1; $gc.ord=$ci }
  $ranked=@($g | Where-Object { $_.rank -gt 0 } | Sort-Object @{Expression={[int]$_.rank}}, @{Expression={[int]$_.documentIndex}}, @{Expression={[int]$_.ord}})
  # ANLZ-aCandidTally-1 S6/B8: `metric` and `aggClass` used to be written HERE, from $g[0], before
  # the winner was known five lines below. When one widget declares the same metric id twice under
  # two display names, that labelled the cell with one column's name over the other column's number -
  # exactly what the comment below claims to prevent. Both now follow the winner. On the unranked
  # path there is no winner, so $g[0] remains the only available identity.
  $lblSrc = $first.metric
  if($ranked.Count -gt 0){ $lblSrc = $ranked[0].metric }
  $aggClass = Get-AggregationClass $lblSrc.id $lblSrc.unit
  $out=[ordered]@{ id=[string]$m.id; metric=[string](Metric-Label $lblSrc) }
  if($ranked.Count -eq 0){
    $basis = Get-CellBasis $m.id $m.unit $first.currencyCode
    $out.type=(Metric-Type $m.id $m.unit $first.currencyCode); $out.direction=(Get-Direction $m.id)
    $out.unit=$m.unit; $out.currency=$first.currencyCode
    $out.aggClass=$aggClass; $out.basis=$basis
    $out.contributingWidgetIds=@(); $out.observedOnWidgetIds=$observedOn
    $out.coverageBasis=$coverageBasis; $out.period=$periods.current
    $out.reason=(Get-MatrixReason $g $aggClass)
    return $out
  }
  # Identity comes from the WINNER, not from $g[0]: when one widget declares the same metric id twice
  # under different display names, taking the name from $g[0] and the value from the winner labels the
  # cell with one column's name and the other column's number.
  $win=$ranked[0]; $c=$win.cell; $cc=$win.currencyCode; $m=$win.metric
  $cmpM = $c.compare
  if($script:compareUntrusted){ $cmpM = $null }   # EXTR-aUniformLattice-1 D5
  $delta = Get-DeltaPct $c.current $cmpM
  $dispCur = Format-Metric $m.id $m.unit $c.current $cc
  $out.current=$c.current; $out.previous=$cmpM; $out.deltaPct=$delta
  $out.displayCurrent=$dispCur
  $out.displayPrevious=(Format-Metric $m.id $m.unit $cmpM $cc)
  $out.displayDelta=(Format-Delta $delta)
  $out.type=(Metric-Type $m.id $m.unit $cc); $out.direction=(Get-Direction $m.id)
  $out.unit=$m.unit; $out.currency=$cc
  $out.hasComparison=[bool]($null -ne $cmpM)
  $out.scope=$(if($win.dimensioned){ "table-total:$($win.dims[0])" }else{ 'account' })
  $out.method=$(if($win.dimensioned){ 'total-row' }else{ 'kpi-widget' })
  $out.aggClass=$aggClass
  $out.basis=(Get-CellBasis $m.id $m.unit $cc)
  $out.contributingWidgetIds=@(@($ranked | ForEach-Object { $_.widgetId }) | Select-Object -Unique)
  $out.observedOnWidgetIds=$observedOn
  $out.coverageBasis=$coverageBasis; $out.period=$periods.current
  # A disagreement keeps the winner's VALUE and records the losers by id only -- never a losing display
  # string (U9 D4/FP-3). Basis mismatch is reported ahead of same-rank because it is the stronger claim.
  # A conflict is only recorded when there is something to disagree ABOUT. Two cloned KPI cards carrying
  # the SAME number are an ordinary report layout, not a discrepancy, and claiming otherwise in facts is
  # the kind of false signal U9 D4 warns teaches readers to discount the channel.
  $losers=@($ranked | Select-Object -Skip 1 | Where-Object { $_.widgetId -ne $win.widgetId })
  if($losers.Count -gt 0){
    $offBasis=@($losers | Where-Object { (Get-BasisVersion $m.id $m.unit $_.currencyCode) -ne $out.basis.basisVersion })
    $sameRankDiff=@($losers | Where-Object { ([int]$_.rank -eq [int]$win.rank) -and ($null -ne $_.cell) -and ([double]$_.cell.current -ne [double]$c.current) })
    $why=$null; $pool=@()
    if($offBasis.Count -gt 0){ $why='basis-mismatch'; $pool=$offBasis }
    elseif($sameRankDiff.Count -gt 0){ $why='same-rank-disagreement'; $pool=$sameRankDiff }
    if($why -and @($pool).Count -gt 0){
      $out.conflict=[ordered]@{ losingWidgetIds=@(@($pool | ForEach-Object { $_.widgetId }) | Select-Object -Unique); reason=$why }
    }
  }
  return $out
}
# ---- comparison caveats (pure, -DefineOnly testable) ----
# A meta.periodResolved date: 'yyyy-MM-dd' parsed with InvariantCulture (a DateTime is accepted as-is).
function ConvertTo-PeriodDate($v){
  if($null -eq $v){ return $null }
  if($v -is [datetime]){ return $v.Date }
  try { return [datetime]::ParseExact([string]$v,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture).Date } catch { return $null }
}
# Is the previous window immediately before the current one (previous.end + 1 day == current.start)?
function Test-AdjacentWindows($pr){
  if($null -eq $pr -or $null -eq $pr.current -or $null -eq $pr.previous){ return $false }
  $cs = ConvertTo-PeriodDate $pr.current.start; $pe = ConvertTo-PeriodDate $pr.previous.end
  if($null -eq $cs -or $null -eq $pe){ return $false }
  return ($pe.AddDays(1) -eq $cs)
}
# The unit a resolved current window spans, for the "adjacent X-over-X" wording on a STATIC primary.
function Get-WindowUnit($pr){
  $s = ConvertTo-PeriodDate $pr.current.start; $e = ConvertTo-PeriodDate $pr.current.end
  if($null -eq $s -or $null -eq $e){ return 'period' }
  if($s.Day -eq 1 -and $e -eq $s.AddMonths(1).AddDays(-1)){ return 'month' }
  # A whole year (calendar or rolling: start + 1 year - 1 day). Year-over-year already compares the same
  # season, so Get-ComparisonCaveats emits no seasonality caveat for it.
  if($e -eq $s.AddYears(1).AddDays(-1)){ return 'year' }
  if($s.Day -eq 1 -and (@(1,4,7,10) -contains $s.Month) -and $e -eq $s.AddMonths(3).AddDays(-1)){ return 'quarter' }
  if((($e - $s).Days + 1) -eq 7){ return 'week' }
  return 'period'
}
function Get-DayCountText([int]$n){ if($n -eq 1){ return '1 day' }; return ([string]$n + ' days') }
# meta.comparisonCaveats. Every entry must be anchored in the report (<!-- caveat:<id> -->, checked by
# the closer), so this emits ONLY these two ids:
#  - seasonality: the comparison is adjacent. Fires on a RELATIVE quarter/month/week primary (as
#    before) or when meta.periodResolved proves an adjacent previous window (so a STATIC monthly report
#    gets it too). At most once. Never for a whole-year window (year-over-year is seasonally matched).
#  - calendar-length: the two resolved windows have different day counts (e.g. Nov 30 vs Oct 31 on the
#    previous-calendar-month basis). Totals scale with days; rates do not. Never on an untrusted basis.
# Both need a comparison in the report ($hasCmp): a caveat on a comparison that is not shown would force
# the writer to anchor a note about nothing.
function Get-ComparisonCaveats($hasCmp,$dateRange,$periodResolved,$compareBasis,$periodLabel){
  # Returned UNWRAPPED (callers collect with @(...)): ordered dicts are not enumerated by the pipeline,
  # and a unary-comma return would nest the list inside a one-element array.
  $out = New-Object System.Collections.ArrayList
  if(-not $hasCmp){ return }
  $meas = $null
  try { if($dateRange -and $dateRange.primary){ $meas = [string]$dateRange.primary.measure } } catch { $meas = $null }
  $unit = $null
  if($meas -in 'quarter','month','week'){ $unit = $meas }
  elseif(Test-AdjacentWindows $periodResolved){ $unit = Get-WindowUnit $periodResolved }
  # A year against the year before covers every season on both sides: telling the reader to
  # "validate against the same period a year earlier" would ask for the comparison already shown.
  if($unit -and $unit -ne 'year'){
    # {id,text}: the id is a stable anchor the report echoes (<!-- caveat:seasonality -->) and the
    # closer greps, so the surfacing check is not a brittle keyword match on free text.
    [void]$out.Add([ordered]@{ id='seasonality'; text="Comparison is $periodLabel, an adjacent $unit-over-$unit. Adjacent-period comparisons can reflect seasonality (e.g. Q1 tax season, Q4 holidays), not just performance - validate against the same period a year earlier before attributing changes to the campaigns." })
  }
  if([string]$compareBasis -ne 'untrusted' -and $periodResolved -and $periodResolved.current -and $periodResolved.previous){
    $cl = $null; $pl = $null
    try { if($null -ne $periodResolved.currentLengthDays){ $cl = [int]$periodResolved.currentLengthDays } elseif($null -ne $periodResolved.lengthDays){ $cl = [int]$periodResolved.lengthDays } } catch { $cl = $null }
    try { if($null -ne $periodResolved.previousLengthDays){ $pl = [int]$periodResolved.previousLengthDays } } catch { $pl = $null }
    if($null -ne $cl -and $null -ne $pl -and $cl -gt 0 -and $pl -gt 0 -and $cl -ne $pl){
      $diff = [math]::Abs($cl - $pl)
      $rel = $(if($cl -lt $pl){ 'fewer' } else { 'more' })
      $cur = ([string]$periodResolved.current.start + ' to ' + [string]$periodResolved.current.end)
      $prv = ([string]$periodResolved.previous.start + ' to ' + [string]$periodResolved.previous.end)
      [void]$out.Add([ordered]@{ id='calendar-length'; text=("The two windows have different lengths: the current window, " + $cur + ", has " + (Get-DayCountText $cl) + ", and the previous window, " + $prv + ", has " + (Get-DayCountText $pl) + ", so the current window has " + (Get-DayCountText $diff) + " " + $rel + ". Totals such as impressions, clicks, cost and conversions move with the number of days, so part of any change in a total comes from that difference in days. Rates such as click-through rate, cost per click and conversion rate do not depend on the number of days.") })
    }
  }
  return $out
}
if($DefineOnly){ return }   # dot-source stops here

# ============================ run ============================
if(-not $InFile){ throw "InFile is required" }
if(-not $OutDir){ $OutDir = Split-Path -Parent $InFile }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$doc = [IO.File]::ReadAllText($InFile) | ConvertFrom-Json   # .NET UTF-8 (Get-Content -Raw mis-reads BOM-less UTF-8 as ANSI in PS 5.1)
# schema gate
if($doc.meta.schemaVersion -notin @(2,3)){ throw "unsupported schemaVersion (need 2 or 3, got '$($doc.meta.schemaVersion)') - re-extract with the current tool" }
if(-not $doc.report -or -not $doc.report.name -or -not $doc.widgets){ throw "not a valid v2 extraction (missing report/widgets)" }
$doc = Scrub-Credential $doc

# EXTR-aUniformLattice-1 D5: the extractor CANNOT decline to send a compare (ComparePeriod! is
# required), so the gate lives here. An explicit 'untrusted' basis means the previous column came from
# a window nobody proved -- suppress every comparative field rather than publish a delta against it.
$script:compareUntrusted = ([string]$doc.meta.compareBasis -eq 'untrusted')
if($script:compareUntrusted){ Write-Host "compareBasis=untrusted -> comparisons suppressed" }
$periods = Derive-Periods $doc.meta.extractedAt $doc.report.dateRange $doc.meta.periodResolved
$periodMeta = Get-PeriodMeta $doc.report.dateRange $doc.report.dateRangeResolved   # U8: D-period read-through
$dataWidgets = @($doc.widgets | Where-Object { $_.kind -eq 'data' })
if($dataWidgets.Count -eq 0){ throw "no data widgets to analyze (all text/empty)" }
# S2/B1: ONE stamping pass, here, before the headline loop, the matrix pass and the breakdown pass.
# All three read these same records, so a later pass never sees an unstamped metric.
foreach($rw in $dataWidgets){ Resolve-CellKeys $rw }

# U3: collect annotations - the account owner's internal notes for the analyst, never shown to the client
# (text widgets that are real notes, not layout headers)
# + optional -NotesFile. Verbatim, non-causal; each gets a stable aid the report anchors (<!-- annotation:aid -->)
# so the closer scopes its numbers to the quoting line only. Credential-in-note is caught by Assert-NoCredential.
$knownNames = @()
foreach($w in $doc.widgets){ if($w.providers){ foreach($pp in $w.providers){ if($pp.name){ $knownNames += [string]$pp.name } } } }
$knownNames += @(@($doc.report.sections) | ForEach-Object { [string]$_.name })
$knownNames = @($knownNames | Where-Object { $_ } | Sort-Object -Unique)
$annotations=@(); $annN=0
# redact any share-link pattern IN the note before it enters facts: a client pasting a live swy.do link
# into a note would otherwise trip the whole-doc Assert-NoCredential and abort every run (fail-closed but
# a pipeline-wedge). Redacting keeps it fail-closed AND lets the report proceed.
foreach($w in $doc.widgets){
  if($w.kind -ne 'text'){ continue }
  $atext = ([string]$w.text).Trim()
  if(Test-IsAnnotation $atext $knownNames){ $atext = ($atext -replace $script:KeyPattern,'[redacted-share-link]'); $annN++; $annotations += [ordered]@{ aid="ANN#$annN"; section=[string]$w.section; source='report'; text=$atext } }
}
foreach($nf in @($NotesFile)){ if($nf -and (Test-Path -LiteralPath $nf)){ $ntext=([IO.File]::ReadAllText($nf)).Trim(); if($ntext){ $ntext = ($ntext -replace $script:KeyPattern,'[redacted-share-link]'); $annN++; $annotations += [ordered]@{ aid="ANN#$annN"; section='(notes)'; source=(Split-Path $nf -Leaf); text=$ntext } } } }


# per-platform headline (role-qualified) + provider discovery.
# U6/A2: provider discovery still walks ALL data widgets (so a blended-only or no-total-only provider keeps
# its platform entry + surfaces GAP_NO_ACCOUNT_TOTAL); a blended widget (D6) and a dimensioned no-total table
# (A1 -> $tr=$null) never SUPPLY a headline value. Every legacy field is populated byte-for-byte as before
# (raw total-row cell, NOT Row-Cur's [double] cast); only the additive `canonical` provenance is new.
$platforms=@{}
$ambiguous=@{}   # S14: providerId -> metric ids whose display name was ambiguous inside its own widget
$displaced=@{}   # U9/D2: per-provider list of rank displacements (a later zero-dim KPI supersedes a doc-earlier table total)
foreach($w in $dataWidgets){
  # discovery: register EVERY provider present on the widget (each side of a blended widget included), so a
  # provider that appears ONLY as a non-primary side of a blended widget still earns a platform entry (empty
  # headline) + GAP_NO_ACCOUNT_TOTAL rather than vanishing silently. Single-provider widgets are unaffected.
  foreach($pe in @($w.providers)){
    if($pe.id -and -not $platforms.ContainsKey($pe.id)){
      $pn = if($pe.name){ $pe.name } else { $pe.id }
      $platforms[$pe.id]=[ordered]@{ id=$pe.id; name=$pn; category=(Get-Category $pe.id); headline=[ordered]@{}; hasComparison=$false; metrics=[ordered]@{} }
    }
  }
  $prov = Get-WidgetProvider $w
  if(-not $prov){ continue }
  if(-not $platforms.ContainsKey($prov)){   # metric-prefix-only widget (no providers[]) discovered here
    $pname = if($w.providers -and @($w.providers).Count -gt 0 -and $w.providers[0].name){ $w.providers[0].name } else { $prov }
    $platforms[$prov]=[ordered]@{ id=$prov; name=$pname; category=(Get-Category $prov); headline=[ordered]@{}; hasComparison=$false; metrics=[ordered]@{} }
  }
  if(Test-Blended $w){ continue }             # D6: never a headline source (discovery above still counted it)
  $tr = Total-Row $w
  if(-not $tr){ continue }                     # A1: dimensioned no-total -> $null -> contributes no headline value
  $cc   = $w.currencyCode
  $dims = @($w.dimensions | Where-Object {$_})
  $isKpi= ($dims.Count -eq 0)
  $scope= if($isKpi){ 'account' } else { "table-total:$($dims[0])" }   # honest scope; never bare 'account' for a table total
  $src  = if($isKpi){ 'kpi-widget' } else { 'total-row' }
  foreach($m in $w.metrics){
    $cell = $tr.metrics.$(Metric-Key $m)
    if(-not $cell){ continue }
    $amb = @(Get-AmbiguousWith $w $m)
    $isAmb = (Test-AmbiguousMetric $w $m)
    if(-not ($cell.current -is [double] -or $cell.current -is [int] -or $cell.current -is [long] -or $cell.current -is [decimal])){ continue }  # scalar-guard: drop echo objects
    $key = $m.id  # role-qualified store key by metric id (dedup across widgets keeps first/total)
    $existing = $null
    if($platforms[$prov].headline.Contains($key)){ $existing = $platforms[$prov].headline[$key] }
    if($null -ne $existing){
      # U9/D2: a TRUE zero-dim KPI (rank 1) supersedes a document-earlier table total (rank 2) for the same
      # metric id; same-rank candidates keep document-order first-wins (identical to pre-U9 for every other pair).
      # Null-check $existing.canonical so a metric id colliding with the boolean 'hasComparison' key (an ordered-
      # dict entry, case-insensitive) degrades to exact pre-U9 first-wins and never corrupts hasComparison / D7.
      if(-not ($isKpi -and $existing.canonical -and ($existing.canonical.source -ne 'kpi-widget'))){ continue }
      if(-not $displaced.ContainsKey($prov)){ $displaced[$prov]=[System.Collections.ArrayList]@() }
      [void]$displaced[$prov].Add([ordered]@{ metricId=$key; supersededWidgetId=$existing.canonical.sourceWidgetId })
    }
    $dir = Get-Direction $m.id
    $cmpVal = $cell.compare
    if($script:compareUntrusted){ $cmpVal = $null }   # EXTR-aUniformLattice-1 D5
    $delta = Get-DeltaPct $cell.current $cmpVal
    $hasCmp = ($null -ne $cmpVal)
    if($hasCmp){ $platforms[$prov].headline.hasComparison=$true; $platforms[$prov].hasComparison=$true }
    $dispCur = (Format-Metric $m.id $m.unit $cell.current $cc)
    $platforms[$prov].headline[$key]=[ordered]@{
      metric=(Metric-Label $m); id=$m.id; unit=$m.unit; type=(Metric-Type $m.id $m.unit $cc); direction=$dir; currency=$cc
      current=$cell.current; previous=$cmpVal; deltaPct=$delta; hasComparison=$hasCmp
      displayCurrent=$dispCur
      displayPrevious=(Format-Metric $m.id $m.unit $cmpVal $cc)
      displayDelta=(Format-Delta $delta)
      # ---- U6 provenance (additive; canonical.display IS displayCurrent so the closer needs no change) ----
      canonical=[ordered]@{ display=$dispCur; sourceWidgetId=$w.id; scope=$scope; period=$periods.current; source=$src }
    }
    # U9/D5: a displaced cell records the widget it superseded (last canonical key; absent on non-flipped cells).
    if($null -ne $existing){ $platforms[$prov].headline[$key].canonical.supersededWidgetId = $existing.canonical.sourceWidgetId }
    # ---- ANLZ-aCandidTally-1 S9/B5/B7: ambiguity disclosure ---------------------------------------
    # Emitted ONLY on a cell whose display name is blank or shared INSIDE ITS OWN WIDGET, so an
    # unambiguous report's canonical block is byte-identical to before (B5). Ambiguity is per-widget
    # because Get-UniqKeySeq allocates a fresh probe map per metric list (B7).
    # Ids only, never a value: the closer indexes findings, annotations and three named headline
    # display properties, and never walks `canonical`, so a value here would still be the wrong thing
    # to publish - the rule is NO METRIC VALUE IN AN INDEXED CONTAINER, and ids-only satisfies it
    # everywhere at once.
    if($isAmb){
      $platforms[$prov].headline[$key].canonical.keyBasis = 'cell-key'
      $platforms[$prov].headline[$key].canonical.ambiguousWith = @($amb)
      if(-not $ambiguous.ContainsKey($prov)){ $ambiguous[$prov]=[System.Collections.ArrayList]@() }
      if($ambiguous[$prov] -notcontains [string]$m.id){ [void]$ambiguous[$prov].Add([string]$m.id) }
    }
  }
}
# U9/D7: platforms that had a displacement recompute comparison flags from the SURVIVING headline cells.
# Value-only: no key is added or removed. Non-flip reports never enter this branch (byte-identical).
foreach($dpk in @($displaced.Keys)){
  if(-not $platforms.ContainsKey($dpk)){ continue }
  $pfD=$platforms[$dpk]; $anyCmp=$false
  foreach($hk in @($pfD.headline.Keys)){
    if($hk -eq 'hasComparison'){ continue }
    if($pfD.headline[$hk].hasComparison){ $anyCmp=$true; break }
  }
  if($pfD.headline.Contains('hasComparison')){ $pfD.headline['hasComparison']=$anyCmp }
  $pfD.hasComparison=$anyCmp
}

# findings
$findings=[ordered]@{ wins=@(); losses=@(); anomalies=@(); discrepancies=@(); dataGaps=@() }
# NOTE: PowerShell variables are case-insensitive, so accumulators must NOT collide with loop vars ($w, etc.)
$wins=[System.Collections.ArrayList]@(); $losses=[System.Collections.ArrayList]@(); $anoms=[System.Collections.ArrayList]@(); $disc=[System.Collections.ArrayList]@(); $gaps=[System.Collections.ArrayList]@()

# GAP_WARNINGS (from extraction)
foreach($warn in @($doc.meta.warnings)){ if($warn){ [void]$gaps.Add([ordered]@{ ruleId='GAP_WARNINGS'; severity='major'; statement=$warn }) } }
# GAP_EXTRACTION_INCOMPLETE (EXTR-aPatientHarvest-1 S14). Unlike every other gap this one says the
# INPUT is untrustworthy rather than one number being unavailable, hence 'critical'. Fires only on an
# EXPLICIT $false: an extraction produced before this change has no such key and must keep passing.
if(($doc.meta.PSObject.Properties.Name -contains 'extractionComplete') -and ($doc.meta.extractionComplete -eq $false)){
  $incW   = @($doc.meta.incompleteWidgets)
  $incWhy = @($incW | ForEach-Object { [string]$_.reason } | Where-Object { $_ } | Sort-Object -Unique)
  $stmt = "extraction did not complete: " + @($incW).Count + " widget(s) returned no data within the fetch budget"
  if($incWhy.Count -gt 0){ $stmt = $stmt + " (" + ($incWhy -join ', ') + ")" }
  $stmt = $stmt + ". Numbers here may be computed over partial data - re-extract before publishing."
  [void]$gaps.Add([ordered]@{ ruleId='GAP_EXTRACTION_INCOMPLETE'; severity='critical'; statement=$stmt })
}
# PROVIDER_FILTERED: --platform pulled a subset; force the exclusion into the report so a partial view is never
# mistaken for a complete one (the completeness gate covers only what was pulled).
$pff = Get-ProviderFilterFinding $doc.meta.providerFilter $doc.meta.providerInventory
if($pff){ [void]$gaps.Add($pff) }
# U6/A2.4: GAP_NO_ACCOUNT_TOTAL - one info finding per provider for metric ids that were OBSERVED (attributed
# by metric-id prefix, so a blended widget contributes each metric to its true owner) but got NO headline cell
# (all their widgets were dimensioned-no-total and/or blended). Info => never force-surfaced => never blocks.
$observed=@{}
foreach($w in $dataWidgets){
  foreach($m in @($w.metrics)){
    $mp=($m.id -split ':')[0]; if(-not $mp){ continue }
    if(-not $observed.ContainsKey($mp)){ $observed[$mp]=[System.Collections.Generic.HashSet[string]]::new() }
    [void]$observed[$mp].Add($m.id)
  }
}
# ANLZ-aUniformLattice-4 (P3): populate the uniform matrix from the SAME key space $observed just built.
# One cell per observed (platform, metricId) -- a value with provenance, or one reason token. Nothing
# reads it yet; P5 is the first consumer. headline{} above is untouched.
$matrixContribs = Get-MatrixContributions $dataWidgets
$contribByKey=@{}
foreach($rc in @($matrixContribs)){
  $ck = ([string]$rc.providerId) + '|' + ([string]$rc.metricId)
  if(-not $contribByKey.ContainsKey($ck)){ $contribByKey[$ck]=[System.Collections.ArrayList]@() }
  [void]$contribByKey[$ck].Add($rc)
}
$anyHidden = [bool](@($doc.widgets | Where-Object { $_.sectionHidden -eq $true }).Count -gt 0)
$provFiltered = [bool](@(@($doc.meta.providerFilter) | Where-Object { ($_ -is [string]) -and $_ }).Count -gt 0)
$covBasis = [ordered]@{ providerFiltered=$provFiltered; hiddenSectionExcluded=$anyHidden }
foreach($prov in @($observed.Keys)){
  if(-not $platforms.ContainsKey($prov)){ continue }
  # $observed is a case-SENSITIVE HashSet while the emitted map is a case-INsensitive ordered dict, so two
  # ids differing only in case would be two entries and one key. Dedupe on the dict's own comparer first.
  $seenCi=@{}
  foreach($mid in @($observed[$prov] | Sort-Object)){
    if($seenCi.ContainsKey([string]$mid)){ continue }
    $seenCi[[string]$mid]=$true
    $grp=$null
    $gk=([string]$prov)+'|'+([string]$mid)
    if($contribByKey.ContainsKey($gk)){ $grp=@($contribByKey[$gk]) }
    if(-not $grp -or @($grp).Count -eq 0){ continue }
    $cellOut = Reduce-MatrixCell $grp $periods $covBasis
    if($cellOut){ $platforms[$prov].metrics[[string]$mid] = $cellOut }
  }
}

foreach($prov in @($observed.Keys)){
  if(-not $platforms.ContainsKey($prov)){ continue }   # only discovered platforms
  $pf=$platforms[$prov]
  # ANLZ-aUniformLattice-6 (P5). MEMBERSHIP IS UNCHANGED: still observed-minus-HEADLINE. Review
  # disproved the premise that matrix coverage equals headline coverage, in BOTH directions, with
  # reproduced fixtures. The matrix refuses hidden-section widgets and the headline does not, so
  # repointing membership would list a metric the headline still publishes; and the headline attributes
  # by Get-WidgetProvider while the matrix attributes by metric prefix, so on a mixed-prefix widget
  # repointing would silently DELETE a correct warning. Only the REASON comes from the matrix.
  $missing=@($observed[$prov] | Where-Object { -not $pf.headline.Contains($_) } | Sort-Object)
  if($missing.Count -eq 0){ continue }
  $shown = if($missing.Count -gt 20){ (@($missing[0..19]) + @("+$($missing.Count-20) more")) } else { $missing }
  # Per-metric cause, from the matrix cell. Today the statement guesses one undifferentiated cause for
  # every metric; the matrix knows the real one. A metric the matrix DID value is one the headline filed
  # under a different platform, which is its own honest answer rather than a missing total.
  $reasonCount=[ordered]@{}
  foreach($mm in $missing){
    $rk='no-matrix-cell'
    $mc=$null
    if($pf.metrics -and $pf.metrics.Contains([string]$mm)){ $mc=$pf.metrics[[string]$mm] }
    if($mc){
      if($mc.Contains('reason')){ $rk=[string]$mc['reason'] } else { $rk='attributed-to-other-platform' }
    }
    if($reasonCount.Contains($rk)){ $reasonCount[$rk]=[int]$reasonCount[$rk]+1 } else { $reasonCount[$rk]=1 }
  }
  # FLAT STRING per U10 D5: the closer stringifies every evidence value, so an object renders as garbage.
  $byReason=(@($reasonCount.Keys | ForEach-Object { $_ + '=' + [string]$reasonCount[$_] }) -join ', ')
  [void]$gaps.Add([ordered]@{
    ruleId='GAP_NO_ACCOUNT_TOTAL'; severity='info'; platform=$pf.name
    statement="no account-level total available for $($missing.Count) metric(s) of $($pf.name): $byReason; metrics: $($shown -join ', ')"
    evidence=[ordered]@{ metrics=@($shown); count="$($missing.Count)"; byReason=$byReason }
  })
}
# U9/D4: GAP_HEADLINE_SOURCE_CHANGED - one info finding per provider with >= 1 rank displacement (a later zero-dim
# KPI superseded a document-earlier table total). Provenance note, routed to $gaps (a sourcing note, NOT a numbers-
# disagree discrepancy). D11-style rollup: ids + count only, NO metric values echoed (the displaced total is
# deliberately not re-surfaced; RECON_SLICE_OVER_ACCOUNT carries values when its gates pass). Flip-only, info.
foreach($dpk in @($displaced.Keys)){
  $items=@($displaced[$dpk]); if($items.Count -eq 0){ continue }
  $dmet=@($items | ForEach-Object { $_.metricId } | Sort-Object -Unique)
  $dwid=@($items | ForEach-Object { $_.supersededWidgetId } | Where-Object { $_ } | Sort-Object -Unique)
  $dshown = if($dmet.Count -gt 20){ (@($dmet[0..19]) + @("+$($dmet.Count-20) more")) } else { $dmet }
  $pnameD = if($platforms.ContainsKey($dpk)){ $platforms[$dpk].name } else { $dpk }
  [void]$gaps.Add([ordered]@{
    ruleId='GAP_HEADLINE_SOURCE_CHANGED'; severity='info'; platform=$pnameD
    statement="headline for $($dmet.Count) metric(s) of ${pnameD} comes from the account KPI card rather than the document-earlier table total: $($dshown -join ', '); superseded widget(s): $($dwid -join ', ')"
    evidence=[ordered]@{ metrics=@($dshown); count="$($dmet.Count)"; supersededWidgets=@($dwid) }
  })
}
# ANLZ-aCandidTally-1 S14: GAP_METRIC_NAME_AMBIGUOUS - one info finding per provider whose widget
# declared two comparer-equal display names, or a blank one, for different metrics. S9's canonical
# keys are the machine-readable record; this is the human-visible signal that the cell-key repair
# fired at all. It copies GAP_HEADLINE_SOURCE_CHANGED exactly: ids and a count, never a metric value,
# which is why that finding was ratified as safe to route through the closer-indexed findings channel.
foreach($apk in @($ambiguous.Keys)){
  $aids=@(@($ambiguous[$apk]) | Sort-Object -Unique); if($aids.Count -eq 0){ continue }
  $ashown = if($aids.Count -gt 20){ (@($aids[0..19]) + @("+$($aids.Count-20) more")) } else { $aids }
  $pnameA = if($platforms.ContainsKey($apk)){ $platforms[$apk].name } else { $apk }
  [void]$gaps.Add([ordered]@{
    ruleId='GAP_METRIC_NAME_AMBIGUOUS'; severity='info'; platform=$pnameA
    statement="$($aids.Count) metric(s) of ${pnameA} share a display name with another metric on the same widget, or carry none; each cell is addressed by its extractor cell key rather than by that name: $($ashown -join ', ')"
    evidence=[ordered]@{ metrics=@($ashown); count="$($aids.Count)" }
  })
}
# U10 rule (a): cost-per-result rankings with no measured downstream value (data_gaps.md Tier 1.1).
# ONE finding per report, listing every affected ads platform. Value attribution is by metric-id
# prefix (blended widgets contribute value metrics to their true owner, like the $observed map).
$valueProv=@{}
foreach($w in $dataWidgets){
  foreach($m in @($w.metrics)){
    if(-not (Test-ValueMetricId $m.id)){ continue }
    $mp=($m.id -split ':')[0]; if(-not $mp -or $valueProv[$mp]){ continue }
    $vmk=Metric-Key $m
    foreach($r in @($w.rows)){ $v=Row-Cur $r $vmk; if($null -ne $v -and $v -gt 0){ $valueProv[$mp]=$true; break } }
  }
}
$rankProv=@{}    # providerId -> $true when it carries >= 1 rankable non-blended ads widget
$explNames=@{}   # providerId -> ArrayList of EXPLICIT cost-per-outcome display names (never raw spend columns)
$pairOnly=@{}    # providerId -> $true when a rankable surface exists only via the cost+outcome PAIR
foreach($w in $dataWidgets){
  if(Test-Blended $w){ continue }
  $prov=Get-WidgetProvider $w; if(-not $prov){ continue }
  if((Get-Category $prov) -ne 'ads'){ continue }
  if(-not (Test-RankableCostWidget $w)){ continue }
  $rankProv[$prov]=$true
  $rmet=Find-Metric $w 'cost_per_conversion|cost_per.*lead|costperactiontype::lead|(^|_)cpa$|(^|_)cpl$'
  if($rmet){
    if(-not $explNames.ContainsKey($prov)){ $explNames[$prov]=[System.Collections.ArrayList]@() }
    if($explNames[$prov] -notcontains [string]$rmet.name){ [void]$explNames[$prov].Add([string]$rmet.name) }
  } else {
    $pairOnly[$prov]=$true
  }
}
$affected=@($rankProv.Keys | Where-Object { -not $valueProv[$_] } | Sort-Object)
if($affected.Count -gt 0){
  $affNames=@($affected | ForEach-Object { if($platforms.ContainsKey($_)){ $platforms[$_].name } else { $_ } })
  $rmNames=@(); $hasPair=$false
  foreach($p in $affected){
    if($explNames.ContainsKey($p)){ foreach($n in @($explNames[$p])){ if($rmNames -notcontains $n){ $rmNames+=$n } } }
    if($pairOnly[$p]){ $hasPair=$true }
  }
  $rmShown = if(@($rmNames).Count -gt 6){ (@($rmNames[0..5]) + @("+$(@($rmNames).Count-6) more")) } else { @($rmNames) }
  # parenthetical lists ONLY explicit cost-per-outcome names; pair-only surfaces get a generic digit-free phrase
  # (raw spend columns like 'Cost'/'Amount spent' are NEVER labelled as cost-per-result comparisons).
  $parts=@()
  if(@($rmShown).Count -gt 0){ $parts+=($rmShown -join ', ') }
  if($hasPair){ $parts+='tables pairing cost with conversions/leads' }
  $paren=($parts -join ' and ')
  [void]$gaps.Add([ordered]@{
    ruleId='GAP_COST_RANKING_NO_VALUE'; severity='major'; requiresDownstreamData=$true
    statement=("Cost-per-result comparisons (" + $paren + ") are reported for " + ($affNames -join ', ') + " with no positive conversion-value, revenue, or ROAS recorded; cost-based rankings order campaigns by acquisition cost alone - confirm downstream (funded/closed) value before treating a cheaper cost-per-result as better.")
    evidence=[ordered]@{ platforms=($affNames -join ', '); rankingMetrics=($rmShown -join ', ') }
  })
}
# per-platform win/loss + gaps
foreach($pk in $platforms.Keys){
  $pf=$platforms[$pk]
  foreach($hk in $pf.headline.Keys){
    $h=$pf.headline[$hk]
    if($null -eq $h.unit -and (Test-Money $h.id $h.unit $h.currency)){ [void]$gaps.Add([ordered]@{ ruleId='GAP_UNIT_UNCONFIRMED'; severity='major'; platform=$pf.name; metric=$h.metric; statement="units unconfirmed for $($pf.name) '$($h.metric)' (unverified provider); figure shown raw ($($h.displayCurrent))" }) }
    if($null -ne $h.deltaPct -and $h.direction -ne 'neutral' -and [math]::Abs($h.deltaPct) -ge $WinLossPct){
      $favorable = (($h.direction -eq 'higher-better' -and $h.deltaPct -gt 0) -or ($h.direction -eq 'lower-better' -and $h.deltaPct -lt 0))
      $conf = if([math]::Abs([double]$h.current) -lt $SmallN -and [math]::Abs([double]($h.previous)) -lt $SmallN){ 'low' } else { 'normal' }
      $rid = if($favorable){ 'WIN' } else { 'LOSS' }
      $f=[ordered]@{ ruleId=$rid; platform=$pf.name; metric=$h.metric; direction=$h.direction; confidence=$conf
        statement="$($pf.name) $($h.metric) $($h.displayCurrent) vs $($h.displayPrevious) ($($h.displayDelta))"
        evidence=[ordered]@{ current=$h.displayCurrent; previous=$h.displayPrevious; delta=$h.displayDelta } }
      if($favorable){ [void]$wins.Add($f) } else { [void]$losses.Add($f) }
    }
  }
}
# ANOM_BUDGET_CONSTRAINED: category-special (ads) - impressions lost to budget past threshold
foreach($pk in $platforms.Keys){
  $pf=$platforms[$pk]; $cfg=$script:RuleCfg[$pf.category]
  if(-not $cfg -or -not $cfg.constrained){ continue }
  foreach($hk in $pf.headline.Keys){
    $h=$pf.headline[$hk]
    if((Get-MetricPart $h.id) -match 'search_lost_is' -and $null -ne $h.current -and [double]$h.current -ge 0.10){
      $isH=Find-SearchImpressionShare $pf.headline
      $isTxt=if($isH){ " ($($isH.metric) $($isH.displayCurrent))" } else { '' }
      $ev=[ordered]@{ lostToBudget=$h.displayCurrent }; if($isH){ $ev.impressionShare=$isH.displayCurrent }
      [void]$anoms.Add([ordered]@{ ruleId='ANOM_BUDGET_CONSTRAINED'; severity='major'; platform=$pf.name; metric=$h.metric; statement="$($pf.name) is budget-constrained: $($h.displayCurrent) of impressions lost to budget$isTxt"; evidence=$ev })
    }
  }
}
# DISC_CROSS_WIDGET: a metric's total disagrees across widgets THAT MEASURE THE SAME POPULATION.
# Key on metricId + dimension-signature: a keyword table (dims Keyword,Ad group) and the account
# KPI (no dims) legitimately differ in scope, so we only compare widgets with identical dim sets.
$byMetric=@{}
foreach($w in $dataWidgets){
  $tr=Total-Row $w; if(-not $tr){continue}
  $dimSig = (@($w.dimensions) | Sort-Object) -join ','
  foreach($m in $w.metrics){
    $cell=$tr.metrics.$(Metric-Key $m); if(-not $cell){continue}
    if(-not ($cell.current -is [double] -or $cell.current -is [int] -or $cell.current -is [long] -or $cell.current -is [decimal])){continue}
    $key="$($m.id)`t$dimSig"
    if(-not $byMetric.ContainsKey($key)){ $byMetric[$key]=@{ mid=$m.id; rows=@() } }
    # ANLZ-aUniformLattice-10: the FOURTH consumer of the D5 gate, and the one that was missing.
    # The loop below iterates 'cur','prev' symmetrically, so an ungated $cell.compare published
    # previous-period numbers inside a force-surfaced discrepancy finding while every CELL-layer
    # comparison was correctly suppressed. Gate at COLLECTION, not at emit: $vals drops $null and
    # the -lt 2 continue then makes the 'prev' arm self-skip, keeping the loop period-agnostic.
    $prevCell = $null
    if(-not $script:compareUntrusted){ $prevCell = $cell.compare }
    $byMetric[$key].rows += @{ wid=$w.id; cur=$cell.current; prev=$prevCell }
  }
}
foreach($key in $byMetric.Keys){
  $mid=$byMetric[$key].mid; $rows=$byMetric[$key].rows; if($rows.Count -lt 2){ continue }
  foreach($per in 'cur','prev'){
    $vals=@($rows | ForEach-Object { $_.$per } | Where-Object { $null -ne $_ })
    if($vals.Count -lt 2){ continue }
    $mn=($vals|Measure-Object -Minimum).Minimum; $mx=($vals|Measure-Object -Maximum).Maximum
    $additive = Test-Additive $mid
    $mismatch = if($additive){ ($mx -ne $mn) } else { ($mx -ne 0 -and (($mx-$mn)/[math]::Abs($mx)) -gt 0.01) }
    $perWord = if($per -eq 'cur'){ 'current' } else { 'previous' }
    $perLabel = if($per -eq 'cur'){ $periods.current } else { $periods.previous }
    if($mismatch){ [void]$disc.Add([ordered]@{ ruleId='DISC_CROSS_WIDGET'; severity='major'; metric=$mid; period=$perLabel; statement="'$mid' ($perWord) differs across same-scope widgets: $mn..$mx" }) }
  }
}

# ---- U7a cross-widget reconciliation (#3 ratio-recompute, #4 detail-vs-total, #5 slice-vs-account) ----
# Only a provably-impossible direction is major (DISC_RATIO_UNIT confirmed-unit ~1e6; DISC_DETAIL_EXCEEDS_TOTAL
# on a partition dim); every other relation is info. Disjoint from DISC_CROSS_WIDGET (identical dimSig only),
# so no pair double-fires. Blended widgets excluded (R6).
$u7discRules=@('DISC_RATIO_UNIT','DISC_RATIO_RECOMPUTE','DISC_DETAIL_EXCEEDS_TOTAL','RECON_SLICE_OVER_ACCOUNT')
foreach($w in $dataWidgets){
  if(Test-Blended $w){ continue }
  $u7f=@(); $u7f+=@(Get-RatioReconFindings $w $periods); $u7f+=@(Get-DetailSumFindings $w $periods); $u7f+=@(Get-SliceAccountFindings $w $dataWidgets $periods)
  foreach($f in $u7f){ if($f.ruleId -in $u7discRules){ [void]$disc.Add($f) } else { [void]$gaps.Add($f) } }
}

# ---- row-level breakdown rules (per-category, config-driven; see Get-BreakdownFindings) ----
foreach($w in $dataWidgets){ foreach($fnd in (Get-BreakdownFindings $w $doc.report.client $platforms)){ [void]$anoms.Add($fnd) } }

# ---- breakdown tables into facts (force-include finding-referenced rows) ----
$plLabels=@{}
foreach($fnd in $anoms){ if($fnd.platform -and $fnd.statement){ foreach($mm in [regex]::Matches([string]$fnd.statement,"'([^']+)'")){ $lbl=$mm.Groups[1].Value; if(-not $plLabels.ContainsKey($fnd.platform)){ $plLabels[$fnd.platform]=@() }; if($plLabels[$fnd.platform] -notcontains $lbl){ $plLabels[$fnd.platform]+=$lbl } } } }
foreach($w in $dataWidgets){
  if(@($w.dimensions).Count -eq 0){ continue }
  $wprov = if($w.providers -and $w.providers.Count -gt 0){ $w.providers[0].id } else { (@($w.metrics)[0].id -split ':')[0] }
  if(-not $platforms.ContainsKey($wprov)){ continue }
  $bd = Get-Breakdown $w 20 $plLabels[$platforms[$wprov].name]
  if($bd){ if(-not $platforms[$wprov].Contains('breakdowns')){ $platforms[$wprov]['breakdowns']=[System.Collections.ArrayList]@() }; [void]$platforms[$wprov]['breakdowns'].Add($bd) }
  $ts = Get-TimeSeries $w
  if($ts){ if(-not $platforms[$wprov].Contains('timeSeries')){ $platforms[$wprov]['timeSeries']=[System.Collections.ArrayList]@() }; [void]$platforms[$wprov]['timeSeries'].Add($ts) }
}

# stable unique fid per finding (ruleId#ordinal) so the report can echo it and the closer can verify surfacing
$fidCounts=@{}
foreach($arr in @($wins,$losses,$anoms,$disc,$gaps)){ foreach($fnd in $arr){ $rid=if($fnd.ruleId){$fnd.ruleId}else{'F'}; if(-not $fidCounts.ContainsKey($rid)){ $fidCounts[$rid]=0 }; $fidCounts[$rid]++; $fnd.fid="$rid#$($fidCounts[$rid])" } }

$findings.wins=@($wins); $findings.losses=@($losses); $findings.anomalies=@($anoms); $findings.discrepancies=@($disc); $findings.dataGaps=@($gaps)

# seasonality caveat: adjacent-period comparisons (QoQ/MoM/WoW) can reflect seasonality, not performance.
# Can't detect from one period, so flag the possibility deterministically (spec 13.3).
$hasCmp=[bool](@($platforms.Values|Where-Object{$_.hasComparison}).Count)
# Built by Get-ComparisonCaveats (seasonality + calendar-length; see there).
$caveats=@(Get-ComparisonCaveats $hasCmp $doc.report.dateRange $doc.meta.periodResolved $doc.meta.compareBasis $periods.label)
$facts=[ordered]@{
  meta=[ordered]@{
    tool='Analyze-SwydoReport.ps1'; factsVersion=5; canonicalVersion=4; matrixVersion=2; computedFrom=$doc.meta.tool
    reportName=$doc.report.name; clientId=$doc.meta.clientId; client=$doc.report.client; extractedAt=$doc.meta.extractedAt
    providerInventory=@($doc.meta.providerInventory); providerFilter=@($doc.meta.providerFilter); annotations=@($annotations)
    currentPeriod=$periods.current; previousPeriod=$periods.previous; periodLabel=$periods.label; periodConfidence=$periods.confidence; period=$periodMeta
    compareBasis=$(if($doc.meta.compareBasis){[string]$doc.meta.compareBasis}else{'unknown'}); periodResolved=$doc.meta.periodResolved
    hasComparison=$hasCmp; comparisonCaveats=$caveats;
    providers=@($platforms.Values | ForEach-Object { [ordered]@{ id=$_.id; name=$_.name; category=$_.category } })
    dataWidgets=$dataWidgets.Count; unitBasis=$doc.meta.unitBasis
    # Carry the extraction's own completeness verdict so the closer can refuse to publish over a
    # partial pull. Absent upstream key reads as complete (pre-change extractions stay publishable).
    extractionComplete=($doc.meta.extractionComplete -ne $false)
    incompleteWidgets=@(@($doc.meta.incompleteWidgets) | ForEach-Object { [string]$_.id } | Where-Object { $_ })
    # EXTR-aPrevPass-1: did the extractor pull the previous window on its own? 'absent' = an older
    # extraction that could not see rows existing only in the previous period.
    previousPass=$(if($doc.meta.PSObject.Properties['previousPass'] -and $doc.meta.previousPass){ [ordered]@{ state=[string]$doc.meta.previousPass.state; rowsAdded=[int]$doc.meta.previousPass.rowsAdded; widgetsWithMismatch=@(@($doc.meta.previousPass.widgetsWithMismatch) | Where-Object { $_ } | ForEach-Object { [string]$_ }); widgetsNotChecked=@(@($doc.meta.previousPass.widgetsNotChecked) | Where-Object { $_ } | ForEach-Object { [string]$_ }) } } else { [ordered]@{ state='absent' } })
  }
  platforms=@($platforms.Values)
  findings=$findings
}
$json = $facts | ConvertTo-Json -Depth 40 -Compress   # machine-consumed (report model + closer); compress to cut context load
Assert-NoCredential $json
$stamp=(Get-Date).ToString('yyyy-MM-dd-HH-mm-ss')
$slug=($doc.report.name -replace '[^A-Za-z0-9]+','-').Trim('-').ToLower(); if(-not $slug){$slug='report'}
$path=Join-Path $OutDir "$stamp-$slug.facts.json"
[IO.File]::WriteAllText($path,$json,(New-Object Text.UTF8Encoding($false)))
Write-Host ("facts -> {0}  (platforms {1}, wins {2}, losses {3}, disc {4}, gaps {5}; period {6}/{7})" -f $path,$facts.platforms.Count,$wins.Count,$losses.Count,$disc.Count,$gaps.Count,$periods.label,$periods.confidence)
