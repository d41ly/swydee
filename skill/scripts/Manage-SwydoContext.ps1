<#
.SYNOPSIS
  Manage-SwydoContext.ps1 - the per-client context trail: what earlier reports said, what was
  recommended, what the account team corrected, and what the client or user told us.

.DESCRIPTION
  Each report used to be written in a vacuum: the archive kept the facts and the report text, but no
  step read them back, so a new report could not follow up its own recommendations and repeated
  mistakes an analyst had already corrected (verified 2026-12-08, Rentex November: the October
  report's form-tracking outage and the excluded 'Local actions - Directions' action were both
  unknown to the November run).

  The trail lives at <ArchiveRoot>/<client-slug>/context-trail.json, beside the dated snapshots and
  ledger.json, so it travels with the archive. One entry per (period, kind):
    kind 'report'     - what swydee delivered for the period (its recommendations and data notes)
    kind 'final-sent' - what was ACTUALLY sent to the client after analyst corrections; outranks 'report'
    kind 'note'       - context learned later (a clarification from the user, a client fact, a fix)

  Modes:
    -Show        print the trail as Markdown (for the analyst; read at Flow step 2c)
    -ExportNotes write the same content as a plain-text notes file for Analyze-SwydoReport.ps1
                 -NotesFile, so a figure from the trail can be cited on an annotation-anchored line
    -Add         add or replace an entry from a JSON file (-EntryFile); same period + kind replaces
    -List        one line per entry
    -Gate        BACKFILL GATE (run before every report): finds every report that exists for the client -
                 delivered reports in -ReportsDir (PDF/Markdown/Word/HTML as sent, top level only;
                 *.internal.* and *.draft.* skipped) and swydee's own archived runs - dates each one to a
                 period (YYYY-MM / YYYY-Qn) and checks the trail covers the most recent -Window DELIVERED
                 periods (archive periods count only when nothing was delivered). A period with a
                 delivered report needs a 'final-sent' entry; an archive-only period needs a 'report'
                 entry. It also BLOCKS when no delivered-reports folder is found (pass -NoReportsDir once
                 the user confirms there is none) and when a delivered file cannot be dated (record it in
                 an entry's sourceFiles). Exit 0 = PASS; 3 = BLOCKED (the output says why and what to
                 read, oldest first); 1 / 2 = unreadable trail / bad arguments. ANY non-zero exit blocks
                 the report. Read-only.
    Entries: recommendations carry ids R1, R2 ...; data issues may carry ids D1, D2 ...; followUps
    refer to either (period + '#R2' / '#D1') and the NEWEST period's follow-up decides (done /
    superseded close it, anything else keeps it open); sourceFiles lists the delivered file names an
    entry was written from. A second -Add of a 'note' for the same period MERGES into it
    (-ReplaceNote replaces); any other kind replaces the same period + kind.

  Every write is credential-scanned (fail-closed) and atomic with a .bak of the previous trail.

.EXAMPLE
  Manage-SwydoContext.ps1 -Show -Client "Rentex"
  Manage-SwydoContext.ps1 -ExportNotes -Client "Rentex" -OutFile <out>\context-notes.txt
  Manage-SwydoContext.ps1 -Add -Client "Rentex" -EntryFile <out>\trail-entry.json
  Manage-SwydoContext.ps1 -Gate -Client "Rentex" -ReportsDir C:\projects\rentex\reports
#>
param(
  [switch]$Show,
  [switch]$ExportNotes,
  [switch]$Add,
  [switch]$List,
  [switch]$Gate,                  # backfill gate: does the trail cover the delivered reports that exist?
  [string]$Client = "",
  [string]$ClientId = "",
  [string]$EntryFile = "",
  [string]$OutFile = "",
  [int]$Last = 6,                 # periods shown / exported, most recent first
  [string]$ReportsDir = "",       # the client's delivered-reports folder (remembered in the trail by -Add)
  [int]$Window = 6,               # -Gate: the most recent N report periods that MUST be in the trail
  [switch]$NoReportsDir,          # -Gate: the user confirmed no reports were delivered outside swydee (archive alone decides)
  [switch]$ReplaceNote,           # -Add: replace the period's note instead of merging into it
  [string]$ArchiveRoot = $(if($PSScriptRoot){ Join-Path (Split-Path $PSScriptRoot -Parent) 'archive' } else { Join-Path $HOME 'swydee-archive' }),
  [switch]$DefineOnly
)
$ErrorActionPreference = 'Stop'
# Dot-sourcing a script binds ITS param block into this scope (it shares -Client, -List, -ArchiveRoot,
# -DefineOnly ...), so snapshot our own parameters first and put them back afterwards.
$__mine=@{}; foreach($n in @('Show','ExportNotes','Add','List','Gate','Client','ClientId','EntryFile','OutFile','Last','ReportsDir','Window','NoReportsDir','ReplaceNote','ArchiveRoot','DefineOnly')){ $__mine[$n]=(Get-Variable -Name $n -ValueOnly) }
. "$PSScriptRoot\Manage-SwydoArchive.ps1" -DefineOnly   # Resolve-ClientSlug, Read-ClientRegistry, Assert-NoCredential, Test-HasCredProps
foreach($n in @($__mine.Keys)){ Set-Variable -Name $n -Value $__mine[$n] }
$ErrorActionPreference = 'Stop'

$script:Kinds    = @('report','final-sent','note')
$script:RecState = @('open','done','partly','not-done','superseded','unknown')
$script:IssState = @('open','resolved')
$script:PeriodRx = '^[0-9]{4}-(0[1-9]|1[0-2]|Q[1-4])$'
$script:MaxText  = 2000

# ---------------- pure, unit-testable helpers ----------------
function Get-KindRank($k){ switch([string]$k){ 'final-sent' { 0 } 'report' { 1 } default { 2 } } }
function Test-TextItem($x){ return ($null -ne $x -and -not [string]::IsNullOrWhiteSpace([string]$x.text) -and ([string]$x.text).Length -le $script:MaxText) }
# Returns a list of problems; empty = valid. Normalizes nothing (the caller stores what it validated).
function Test-TrailEntry($e){
  $bad=@()
  if($null -eq $e){ return @('entry is empty') }
  if([string]$e.period -notmatch $script:PeriodRx){ $bad += "period must be YYYY-MM or YYYY-Qn (got '$([string]$e.period)')" }
  if([string]$e.kind -notin $script:Kinds){ $bad += "kind must be one of: $($script:Kinds -join ', ')" }
  if(-not [string]::IsNullOrWhiteSpace([string]$e.summary) -and ([string]$e.summary).Length -gt $script:MaxText){ $bad += 'summary is too long' }
  $recs=@($e.recommendations | Where-Object { $null -ne $_ })
  # The rollup reads recommendations from report / final-sent entries only, so a note's would vanish.
  if([string]$e.kind -eq 'note' -and $recs.Count -gt 0){ $bad += "a 'note' entry cannot carry recommendations - record them on the period's report or final-sent entry" }
  # Ids are R1, R2 ... exactly (case-sensitive) and unique: a follow-up can only close what its ref can name.
  $seen=@{}; $i=0; foreach($r in $recs){ $i++
    if(-not (Test-TextItem $r)){ $bad += "recommendations[$i] needs text" }
    $rid=[string]$r.id
    if($rid -cnotmatch '^R[0-9]+$'){ $bad += "recommendations[$i].id must be R1, R2, ... (got '$rid')" }
    elseif($seen.ContainsKey($rid)){ $bad += "recommendations[$i].id '$rid' is used twice" } else { $seen[$rid]=$true }
    if($r.status -and [string]$r.status -notin $script:RecState){ $bad += "recommendations[$i].status must be one of: $($script:RecState -join ', ')" } }
  $i=0; foreach($f in @($e.followUps | Where-Object { $null -ne $_ })){ $i++
    if([string]$f.ref -cnotmatch '^[0-9]{4}-(0[1-9]|1[0-2]|Q[1-4])\x23[RD][0-9]+$'){ $bad += "followUps[$i].ref must look like 2026-10" + [char]35 + "R2 (a recommendation) or 2026-10" + [char]35 + "D1 (a data issue)" }
    if([string]$f.status -notin $script:RecState){ $bad += "followUps[$i].status must be one of: $($script:RecState -join ', ')" } }
  $seen=@{}; $i=0; foreach($d in @($e.dataIssues | Where-Object { $null -ne $_ })){ $i++
    if(-not (Test-TextItem $d)){ $bad += "dataIssues[$i] needs text" }
    if($d.status -and [string]$d.status -notin $script:IssState){ $bad += "dataIssues[$i].status must be open or resolved" }
    if($d.id){ $did=[string]$d.id; if($did -cnotmatch '^D[0-9]+$'){ $bad += "dataIssues[$i].id must be D1, D2, ... (got '$did')" } elseif($seen.ContainsKey($did)){ $bad += "dataIssues[$i].id '$did' is used twice" } else { $seen[$did]=$true } } }
  foreach($k in 'accountFacts','corrections'){ $i=0; foreach($x in @($e.$k | Where-Object { $null -ne $_ })){ $i++; if(-not (Test-TextItem $x)){ $bad += "$k[$i] needs text" } } }
  # sourceFiles: the delivered files this entry was written from (file names, no folders). The gate
  # treats a file named here as accounted for, including one it cannot date by itself.
  $i=0; foreach($x in @($e.sourceFiles | Where-Object { $null -ne $_ })){ $i++; if([string]::IsNullOrWhiteSpace([string]$x) -or ([string]$x).Length -gt 260 -or ([string]$x) -match '[\\/]'){ $bad += "sourceFiles[$i] must be a file name without folders" } }
  return $bad
}
# Chronological key for a period: a quarter sorts at its last month, just after that month's own
# report (a Q3 review is written after September's). A plain string sort would put '2026-Q3' above
# '2026-11' ('Q' sorts after digits), making the quarter look like the newest period.
function Get-PeriodKey($p){
  $p=[string]$p
  if($p -match '^([0-9]{4})-Q([1-4])$'){ return ('{0}-{1:00}-1' -f $Matches[1], ([int]$Matches[2]*3)) }
  return ($p + '-0')
}
# Sort newest period first, then final-sent > report > note within a period.
function Get-SortedEntries($entries){
  return @(@($entries) | Where-Object { $null -ne $_ } | Sort-Object @{ Expression={ Get-PeriodKey $_.period }; Descending=$true }, @{ Expression={ Get-KindRank $_.kind }; Descending=$false })
}
# What the trail last said about each referenced item (a recommendation 2026-10#R2 or a data issue
# 2026-10#D1): the NEWEST period's follow-up wins, so a later 'not-done' re-opens what an earlier
# entry closed; within a period the best-ranked entry wins (final-sent over report over note), so an
# analyst's correction outranks swydee's own draft.
function Get-RefStatus($entries){
  $st=@{}
  foreach($e in (Get-SortedEntries $entries)){
    foreach($f in @($e.followUps | Where-Object { $null -ne $_ })){ $ref=[string]$f.ref; if(-not $st.ContainsKey($ref)){ $st[$ref]=[string]$f.status } }
  }
  return $st
}
function Test-ClosedStatus($s){ return ([string]$s -in @('done','superseded')) }
# The recommendations still open: taken from each period's best report / final-sent entry. A
# follow-up's status overrides the recommendation's own; 'not-done' stays open (a choice the team
# must re-make or drop explicitly).
function Get-OpenRecommendations($entries){
  $sorted = Get-SortedEntries $entries
  $refSt = Get-RefStatus $entries
  $seen=@{}; $out=@()
  foreach($e in $sorted){
    if([string]$e.kind -eq 'note'){ continue }
    $p=[string]$e.period; if($seen.ContainsKey($p)){ continue }   # best entry per period only
    $seen[$p]=$true
    foreach($r in @($e.recommendations | Where-Object { $null -ne $_ })){
      $ref = $p + [char]35 + [string]$r.id
      if($refSt.ContainsKey($ref)){ if(Test-ClosedStatus $refSt[$ref]){ continue } }
      elseif(Test-ClosedStatus $r.status){ continue }
      $out += [ordered]@{ ref=$ref; text=[string]$r.text; from=[string]$e.kind }
    }
  }
  return @($out)
}
# Data issues not resolved: per period, the best report / final-sent entry's issues plus every note's
# (a note carries clarifications the report entry does not). An issue with an id (D1) can be closed
# later by a follow-up on <period>#D1 with status done / superseded.
function Get-OpenDataIssues($entries){
  $refSt = Get-RefStatus $entries
  $seen=@{}; $out=@()
  foreach($e in (Get-SortedEntries $entries)){
    $p=[string]$e.period
    if([string]$e.kind -ne 'note'){ if($seen.ContainsKey($p)){ continue }; $seen[$p]=$true }
    foreach($d in @($e.dataIssues | Where-Object { $null -ne $_ })){
      $ref=$null; if($d.id){ $ref = $p + [char]35 + [string]$d.id }
      if($ref -and $refSt.ContainsKey($ref)){ if(Test-ClosedStatus $refSt[$ref]){ continue } }
      elseif([string]$d.status -eq 'resolved'){ continue }
      $out += [ordered]@{ period=$p; id=$(if($d.id){[string]$d.id}else{$null}); text=[string]$d.text }
    }
  }
  return @($out)
}
# Merge a new note into the period's existing note: items are appended, an item whose text (or a
# follow-up whose ref) is already there is kept once. A second clarification in the same month must
# not silently replace the first.
function Merge-NoteEntry($old,$new){
  $m=[ordered]@{ period=[string]$new.period; kind='note' }
  $srcs=@(@([string]$old.source,[string]$new.source) | Where-Object { $_ } | Select-Object -Unique)
  if($srcs.Count){ $m.source = ($srcs -join '; ') }
  if($new.summary){ $m.summary=[string]$new.summary } elseif($old.summary){ $m.summary=[string]$old.summary }
  foreach($k in 'dataIssues','accountFacts','corrections'){
    $items=@($old.$k | Where-Object { $null -ne $_ }); $have=@{}; foreach($x in $items){ $have[[string]$x.text]=$true }
    foreach($x in @($new.$k | Where-Object { $null -ne $_ })){ if(-not $have.ContainsKey([string]$x.text)){ $items += $x; $have[[string]$x.text]=$true } }
    $m[$k]=$items
  }
  $fu=@($old.followUps | Where-Object { $null -ne $_ }); $have=@{}; foreach($x in $fu){ $have[[string]$x.ref]=$true }
  foreach($x in @($new.followUps | Where-Object { $null -ne $_ })){ if($have.ContainsKey([string]$x.ref)){ $fu=@($fu | Where-Object { [string]$_.ref -ne [string]$x.ref }) }; $fu += $x; $have[[string]$x.ref]=$true }
  $m.followUps=$fu
  $sf=@(@($old.sourceFiles) + @($new.sourceFiles) | Where-Object { $_ } | Select-Object -Unique); if($sf.Count){ $m.sourceFiles=$sf }
  return $m
}
function Format-Trail($trail,$lastN,$asNotes){
  $entries = Get-SortedEntries $trail.entries
  $periods = @($entries | ForEach-Object { [string]$_.period } | Select-Object -Unique | Select-Object -First $lastN)
  $L=New-Object System.Collections.Generic.List[string]
  $h1 = if($asNotes){ 'CONTEXT TRAIL (internal briefing from earlier reports; never quoted to the client)' } else { "# Context trail: $([string]$trail.client)" }
  $L.Add($h1); $L.Add('')
  $openR = Get-OpenRecommendations $entries
  $L.Add($(if($asNotes){'Open recommendations from earlier reports (follow each up):'}else{'## Open recommendations (follow each up in this report)'}))
  if(@($openR).Count -eq 0){ $L.Add('- none on record') } else { foreach($r in $openR){ $L.Add("- [$($r.ref)] $($r.text)") } }
  $L.Add('')
  $openD = Get-OpenDataIssues $entries
  $L.Add($(if($asNotes){'Known data issues not marked resolved:'}else{'## Known data issues not marked resolved'}))
  if(@($openD).Count -eq 0){ $L.Add('- none on record') } else { foreach($d in $openD){ $L.Add("- ($($d.period)$(if($d.id){[char]35 + $d.id})) $($d.text)") } }
  $L.Add('')
  foreach($p in $periods){
    $L.Add($(if($asNotes){"PERIOD $p"}else{"## $p"}))
    foreach($e in @($entries | Where-Object { [string]$_.period -eq $p })){
      $L.Add($(if($asNotes){"[$([string]$e.kind)] $([string]$e.source)"}else{"### $([string]$e.kind) - $([string]$e.source)"}))
      if($e.summary){ $L.Add("Summary: $([string]$e.summary)") }
      foreach($r in @($e.recommendations | Where-Object { $null -ne $_ })){ $st=$(if($r.status){" ($([string]$r.status))"}else{''}); $L.Add("- Recommendation $([string]$r.id)$st`: $([string]$r.text)") }
      foreach($f in @($e.followUps | Where-Object { $null -ne $_ })){ $L.Add("- Follow-up on $([string]$f.ref): $([string]$f.status)$(if($f.note){' - ' + [string]$f.note})") }
      foreach($d in @($e.dataIssues | Where-Object { $null -ne $_ })){ $L.Add("- Data issue$(if($d.id){' ' + [string]$d.id})$(if($d.status){' (' + [string]$d.status + ')'}): $([string]$d.text)") }
      foreach($a in @($e.accountFacts | Where-Object { $null -ne $_ })){ $L.Add("- Account fact$(if($a.from){' (from ' + [string]$a.from + ')'}): $([string]$a.text)") }
      foreach($c in @($e.corrections | Where-Object { $null -ne $_ })){ $L.Add("- Analyst correction: $([string]$c.text)") }
      $L.Add('')
    }
  }
  return ($L -join "`n")
}

# ---------------- backfill gate helpers (pure) ----------------
$script:MonthRx = '(?i)(?<![A-Za-z])(January|February|March|April|May|June|July|August|September|October|November|December)(?![A-Za-z])[\s_,.-]*(20[0-9]{2})(?![0-9])'
$script:QuarterRx = '(?i)(?:(?<![A-Za-z0-9])Q([1-4])[\s_-]*(20[0-9]{2})(?![0-9])|(?<![0-9])(20[0-9]{2})[\s_-]*Q([1-4])(?![0-9]))'
$script:RangeRx = '(20[0-9]{2}-[0-9]{2}-[0-9]{2})(?:\.\.|_| to | - |/)(20[0-9]{2}-[0-9]{2}-[0-9]{2})'
$script:DeliveredExt = @('.pdf','.md','.docx','.doc','.html','.htm')
# A date range -> its period when it is exactly one calendar month or quarter, else $null.
function Get-PeriodFromRange($from,$to){
  try { $a=[datetime]::ParseExact([string]$from,'yyyy-MM-dd',$null); $b=[datetime]::ParseExact([string]$to,'yyyy-MM-dd',$null) } catch { return $null }
  if($a.Day -ne 1){ return $null }
  if($b -eq $a.AddMonths(1).AddDays(-1)){ return $a.ToString('yyyy-MM') }
  if(($a.Month % 3) -eq 1 -and $b -eq $a.AddMonths(3).AddDays(-1)){ return ('{0}-Q{1}' -f $a.Year, [int](($a.Month+2)/3)) }
  return $null
}
# Period named in a piece of text (a file name or a report's first lines). A named quarter or month
# outranks a date range: a delivered file can carry a stale range in its name (verified: Rentex's
# October report was saved as '..._2026-09-01_2026-09-30-1.pdf'). Returns @{ period; how; conflict }.
function Get-PeriodFromText([string]$t,[bool]$isFileName){
  $named=$null; $how=$null
  $m=[regex]::Match($t,$script:QuarterRx)
  if($m.Success){ if($m.Groups[1].Success){ $named=('{0}-Q{1}' -f $m.Groups[2].Value,$m.Groups[1].Value) } else { $named=('{0}-Q{1}' -f $m.Groups[3].Value,$m.Groups[4].Value) }; $how="names '$($m.Value.Trim())'" }
  if(-not $named){ $m=[regex]::Match($t,$script:MonthRx); if($m.Success){ $mi=[array]::IndexOf(@('january','february','march','april','may','june','july','august','september','october','november','december'),$m.Groups[1].Value.ToLower())+1; $named=('{0}-{1:00}' -f $m.Groups[2].Value,$mi); $how="names '$($m.Value.Trim())'" } }
  $ranged=$null; $m=[regex]::Match($t,$script:RangeRx); if($m.Success){ $ranged=Get-PeriodFromRange $m.Groups[1].Value $m.Groups[2].Value }
  if($named){ $c=$null; if($ranged -and $ranged -ne $named){ $c="its date range reads as $ranged" }; return @{ period=$named; how=$how; conflict=$c } }
  if($ranged){ return @{ period=$ranged; how='date range'; conflict=$null } }
  if($isFileName){ $m=[regex]::Match($t,'^(20[0-9]{2})-(0[1-9]|1[0-2])(?![0-9]|-[0-9]{2})'); if($m.Success){ return @{ period=$m.Value; how='YYYY-MM prefix'; conflict=$null } } }
  return $null
}
function Test-DeliveredFile($f){
  if($f.PSIsContainer){ return $false }
  if($script:DeliveredExt -notcontains $f.Extension.ToLower()){ return $false }
  if($f.Name -match '(?i)\.(internal|draft)\.'){ return $false }
  return $true
}
function Get-FilePeriod($f){
  $r=Get-PeriodFromText $f.Name $true
  if($r){ $r.how = 'file name ' + $r.how; return $r }
  if($f.Extension -match '(?i)^\.(md|html?)$'){
    try { $lines=@(Get-Content -LiteralPath $f.FullName -TotalCount 15 -Encoding UTF8) } catch { $lines=@() }
    # The title (first heading) is read first and on its own: a quarter or month mentioned further
    # down ("on track for the Q4 2026 target") must not outrank the period the title names.
    $ti=-1; for($k=0; $k -lt $lines.Count; $k++){ if([string]$lines[$k] -match '^\s*(\x23|<h[1-6])'){ $ti=$k; break } }
    if($ti -ge 0){
      $title=[string]$lines[$ti]
      $r=Get-PeriodFromText $title $false
      if($r){ $r.how = 'title ' + $r.how; return $r }
      # A title naming only the month ("October performance review"): the year is the latest one in
      # which that month falls on or before the delivery date in the file name (YYYY-MM-DD prefix) or,
      # failing that, the file's last-write date. Case-sensitive and capitalised, so the verb "may" or
      # "march" in a title is not read as a month.
      $m=[regex]::Match($title,'(?<![A-Za-z])(January|February|March|April|May|June|July|August|September|October|November|December)(?![A-Za-z])')
      if($m.Success -and -not ($m.Value -eq 'May' -and $title -cmatch 'May (be|change|need|help|not|have|affect|apply)')){
        $dm=[regex]::Match($f.Name,'^(20[0-9]{2})-([0-9]{2})-([0-9]{2})')
        $ref=$f.LastWriteTime; $refHow='file date'
        if($dm.Success){ try { $ref=[datetime]::ParseExact($dm.Value,'yyyy-MM-dd',$null); $refHow='delivery date in the name' } catch {} }
        $mi=[array]::IndexOf(@('january','february','march','april','may','june','july','august','september','october','november','december'),$m.Groups[1].Value.ToLower())+1
        $y=$ref.Year; if($mi -gt $ref.Month){ $y-- }
        return @{ period=('{0}-{1:00}' -f $y,$mi); how="title names '$($m.Value)', year from the $refHow"; conflict='the year is inferred' }
      }
    }
    $body=@(for($k=0; $k -lt $lines.Count; $k++){ if($k -ne $ti){ $lines[$k] } }) -join "`n"
    $r=Get-PeriodFromText $body $false
    if($r){ $r.how = 'opening lines ' + $r.how; return $r }
  }
  return $null
}
# Evaluate the gate. $delivered / $archived: @{ period -> @(names) }. Returns rows + verdict (pure).
# The window counts DELIVERED periods when the client has any: an archived swydee run that was never
# delivered must not push a delivered report out of the window (it is only 'optional').
function Get-GateVerdict($entries,$delivered,$archived,$winN){
  $all=@(@($delivered.Keys) + @($archived.Keys) | Select-Object -Unique | Sort-Object @{ Expression={ Get-PeriodKey $_ }; Descending=$true })
  $hasDelivered = (@($delivered.Keys).Count -gt 0)
  $rows=@(); $i=0
  foreach($p in $all){
    $d=@($delivered[$p] | Where-Object { $_ }); $a=@($archived[$p] | Where-Object { $_ })
    if((-not $hasDelivered) -or $d.Count -gt 0){ $i++ }
    $inWin = ($i -le $winN) -and ((-not $hasDelivered) -or $d.Count -gt 0)
    $kinds=@($entries | Where-Object { $null -ne $_ -and [string]$_.period -eq $p } | ForEach-Object { [string]$_.kind })
    if($d.Count -gt 0){
      if($kinds -contains 'final-sent'){ $st='covered' }
      elseif($kinds -contains 'report'){ $st=$(if($inWin){'NEEDS-FINAL-SENT'}else{'older'}) }
      else { $st=$(if($inWin){'MISSING'}else{'older'}) }
    } else {
      if(($kinds -contains 'report') -or ($kinds -contains 'final-sent')){ $st='covered' }
      elseif($hasDelivered){ $st='optional' }
      elseif(-not $inWin){ $st='older' }
      else { $st='MISSING' }
    }
    $rows += [ordered]@{ period=$p; status=$st; delivered=$d; archived=$a; kinds=$kinds }
  }
  $blocking=@($rows | Where-Object { $_.status -in @('MISSING','NEEDS-FINAL-SENT') })
  return [ordered]@{ rows=$rows; blocking=$blocking; pass=($blocking.Count -eq 0) }
}

if($DefineOnly){ return }

function Fail($m,$c){ [Console]::Error.WriteLine([string]$m); exit [int]$c }
$modes=@($Show,$ExportNotes,$Add,$List,$Gate | Where-Object { $_ }).Count
if($modes -ne 1){ Fail 'choose exactly one of -Show, -ExportNotes, -Add, -List, -Gate' 2 }
if(-not $Client -and -not $ClientId){ Fail '-Client (or -ClientId) is required' 2 }
# Only -Add creates the archive root; every other mode is read-only.
if(Test-Path -LiteralPath $ArchiveRoot){ $rootFull=(Resolve-Path -LiteralPath $ArchiveRoot).ProviderPath; $reg=Read-ClientRegistry $rootFull }
elseif($Add){ New-Item -ItemType Directory -Force -Path $ArchiveRoot | Out-Null; $rootFull=(Resolve-Path -LiteralPath $ArchiveRoot).ProviderPath; $reg=Read-ClientRegistry $rootFull }
else { $rootFull=[IO.Path]::GetFullPath($ArchiveRoot); $reg=[ordered]@{ clients=@{} } }
# An id the registry does not know, with no name, would resolve to the generic slug 'client' and
# mix unrelated clients into one trail: refuse it.
if($ClientId -and -not $Client -and -not ($reg.clients -and $reg.clients.ContainsKey($ClientId))){ Fail "client id '$ClientId' is not in the archive registry - pass -Client with the client's name" 2 }
$res=Resolve-ClientSlug $ClientId $Client $reg.clients
$registered=$false
foreach($k in @($reg.clients.Keys)){ $c=$reg.clients[$k]
  if(($ClientId -and $k -eq $ClientId) -or (-not $ClientId -and (([string]$c.name -eq $Client) -or (@($c.aliases) -contains $Client)))){ $res=[ordered]@{ slug=[string]$c.slug; name=[string]$c.name }; $registered=$true; break } }
if([string]::IsNullOrWhiteSpace([string]$res.slug) -or [string]$res.slug -eq 'client'){ Fail "could not resolve a client folder from '$Client$ClientId' - pass the client's name as the archive registry has it" 2 }
$dir=Join-Path $rootFull ([string]$res.slug)
$path=Join-Path $dir 'context-trail.json'
$trail=[ordered]@{ version=1; client=[string]$res.name; entries=@() }
if(Test-Path -LiteralPath $path){
  try { $j=[IO.File]::ReadAllText($path) | ConvertFrom-Json } catch { Fail "context trail '$path' is unreadable - refusing (fix or restore $path.bak)" 1 }
  $trail.client=[string]$j.client; $trail.entries=@($j.entries | Where-Object { $null -ne $_ })
  if($j.reportsDir){ $trail.reportsDir=[string]$j.reportsDir }
}

if($Gate){
  if($Window -lt 1){ Fail '-Window must be 1 or more' 2 }
  # Where the delivered reports live: -ReportsDir, else the folder the trail remembers, else .\reports
  # (unconfirmed: the working folder may belong to another client, so it is never remembered).
  $rd=$null; $rdHow=$null
  if($ReportsDir){ if(-not (Test-Path -LiteralPath $ReportsDir -PathType Container)){ Fail "-ReportsDir '$ReportsDir' is not a folder" 2 }; $rd=(Resolve-Path -LiteralPath $ReportsDir).ProviderPath; $rdHow='given' }
  elseif($trail.reportsDir -and (Test-Path -LiteralPath $trail.reportsDir -PathType Container)){ $rd=[string]$trail.reportsDir; $rdHow='remembered in the trail' }
  elseif(Test-Path -LiteralPath (Join-Path (Get-Location).ProviderPath 'reports') -PathType Container){ $rd=(Join-Path (Get-Location).ProviderPath 'reports'); $rdHow="found under the working folder - UNCONFIRMED: check it holds this client's reports, then pass it as -ReportsDir" }
  # Files an entry says it was written from are accounted for, dated or not.
  $named=@{}; foreach($e in @($trail.entries)){ foreach($x in @($e.sourceFiles)){ if($x){ $named[[string]$x]=[string]$e.period } } }
  $delivered=@{}; $archived=@{}; $undated=@(); $conflicts=@()
  if($rd){
    foreach($f in @(Get-ChildItem -LiteralPath $rd -File | Where-Object { Test-DeliveredFile $_ })){
      $r=Get-FilePeriod $f
      if(-not $r){ if(-not $named.ContainsKey($f.Name)){ $undated += $f.Name }; continue }
      if(-not $delivered.ContainsKey($r.period)){ $delivered[$r.period]=@() }
      $delivered[$r.period] += $f.Name
      if($r.conflict -and -not $named.ContainsKey($f.Name)){ $conflicts += "$($f.Name): dated $($r.period) ($($r.how)), but $($r.conflict) - confirm by opening it" }
    }
  }
  $archNotes=@()
  if(Test-Path -LiteralPath $dir){
    foreach($sd in @(Get-ChildItem -LiteralPath $dir -Directory)){
      $mf=Join-Path $sd.FullName 'manifest.json'; if(-not (Test-Path -LiteralPath $mf)){ continue }
      try { $man=[IO.File]::ReadAllText($mf) | ConvertFrom-Json } catch { $archNotes += "$($sd.Name): manifest unreadable"; continue }
      $rep=@($man.files | Where-Object { [string]$_.role -eq 'report' } | Select-Object -First 1)
      if($rep.Count -eq 0){ continue }
      $m=[regex]::Match([string]$man.periodLabel,'^(20[0-9]{2}-[0-9]{2}-[0-9]{2})\.\.(20[0-9]{2}-[0-9]{2}-[0-9]{2})')
      $p=$null; if($m.Success){ $p=Get-PeriodFromRange $m.Groups[1].Value $m.Groups[2].Value }
      if(-not $p){ $archNotes += "$($sd.Name): not a calendar month or quarter ($([string]$man.periodLabel)) - not checked"; continue }
      if(-not $archived.ContainsKey($p)){ $archived[$p]=@() }
      $archived[$p] += ($sd.Name + '\' + [string]$rep[0].name)
    }
  }
  $v=Get-GateVerdict $trail.entries $delivered $archived $Window
  # Blocking reasons beyond missing periods: no reports folder (unless the user confirmed there is
  # none) and delivered files that could not be dated (unless an entry names them in sourceFiles).
  $noFolder = (-not $rd) -and (-not $NoReportsDir)
  $pass = $v.pass -and (-not $noFolder) -and ($undated.Count -eq 0)
  $L=New-Object System.Collections.Generic.List[string]
  if($pass -and @($v.rows).Count -eq 0){ $L.Add("CONTEXT GATE: PASS - no earlier report found for '$($res.name)'; nothing to backfill from.") }
  elseif($pass){ $L.Add("CONTEXT GATE: PASS - the trail covers the most recent report period(s) for '$($res.name)'.") }
  else {
    $why=@()
    if(@($v.blocking).Count){ $why += "$(@($v.blocking).Count) period(s) have reports but no trail entry" }
    if($noFolder){ $why += 'no delivered-reports folder was found' }
    if($undated.Count){ $why += "$($undated.Count) delivered file(s) could not be dated" }
    $L.Add("CONTEXT GATE: BLOCKED for '$($res.name)' - $($why -join '; '). Resolve before analysing.")
  }
  $L.Add("trail: $path$(if(@($trail.entries).Count -eq 0){' (does not exist yet)'})")
  if(-not $registered){
    $names=@($reg.clients.Keys | ForEach-Object { [string]$reg.clients[$_].name } | Sort-Object)
    $L.Add("note: '$Client$(if(-not $Client){$ClientId})' is not in the archive registry$(if($names.Count){' (registered: ' + ($names -join ', ') + ')'}) - if this client has archived runs, use the name exactly as registered so the trail and the snapshots share one folder.")
  }
  if($rd){ $L.Add("delivered reports: $rd ($rdHow)") }
  elseif($NoReportsDir){ $L.Add('delivered reports: none (confirmed with -NoReportsDir); the archive alone decides') }
  else { $L.Add('delivered reports: NONE FOUND - ask the user where the reports sent to this client live and re-run with -ReportsDir <folder>, or with -NoReportsDir if they confirm there are none') }
  $L.Add("archive: $dir")
  $L.Add('')
  foreach($r in $v.rows){
    $L.Add(("- {0,-8} {1,-17} trail: {2}" -f $r.period,$r.status,$(if(@($r.kinds).Count){(@($r.kinds) -join ', ')}else{'none'})))
    foreach($n in $r.delivered){ $L.Add("    delivered: $n") }
    foreach($n in $r.archived){ $L.Add("    archived swydee run: $n") }
  }
  if($conflicts.Count){ $L.Add(''); $L.Add('Check the period of:'); foreach($c in $conflicts){ $L.Add("- $c") } }
  if($undated.Count){ $L.Add(''); $L.Add("Could not date - BLOCKING (open each: if it is a report, record it under its period and list the file name in that entry's sourceFiles; if it is not a report, record a note entry for the current period whose sourceFiles names it):"); foreach($u in $undated){ $L.Add("- $u") } }
  if($archNotes.Count){ $L.Add(''); $L.Add('Archived runs not checked:'); foreach($a in $archNotes){ $L.Add("- $a") } }
  if(@($v.blocking).Count){
    $L.Add('')
    $L.Add('To backfill, oldest blocking period first:')
    $L.Add("  1. Read the delivered report(s) listed (the PDF as sent outranks a Markdown copy); for an archive-only period read the archived report file under $dir.")
    $L.Add("  2. Write one entry per period: kind 'final-sent' for a delivered report, 'report' for an archived swydee run; its recommendations (R1..), data issues (D1..), account facts, sourceFiles, and followUps on the previous period's recommendations (done / partly / not-done / superseded, only where the later report shows it).")
    $rdArg=''; if($rd -and $rdHow -eq 'given'){ $rdArg=' -ReportsDir "' + $rd + '"' }
    $L.Add('  3. Manage-SwydoContext.ps1 -Add -Client "' + [string]$res.name + '" -EntryFile <entry.json>' + $rdArg + ' ; then re-run -Gate until PASS.')
    $L.Add("  Never invent content: if a report cannot be read, record a 'final-sent' entry whose summary says it could not be read, with no recommendations.")
  }
  Assert-NoCredential ($L -join "`n")
  Write-Output ($L -join "`n")
  if($pass){ exit 0 } else { exit 3 }
}
if($List){
  if(@($trail.entries).Count -eq 0){ Write-Host "no context trail for '$($res.name)' ($path)"; exit 0 }
  $out=@(foreach($e in (Get-SortedEntries $trail.entries)){ "{0,-8} {1,-11} recs={2} issues={3} facts={4}  {5}" -f $e.period,$e.kind,@($e.recommendations | Where-Object { $null -ne $_ }).Count,@($e.dataIssues | Where-Object { $null -ne $_ }).Count,@($e.accountFacts | Where-Object { $null -ne $_ }).Count,$e.source })
  Assert-NoCredential ($out -join "`n")
  foreach($o in $out){ Write-Host $o }
  exit 0
}
if($Show -or $ExportNotes){
  if(@($trail.entries).Count -eq 0){
    if($Show){ Write-Host "no context trail yet for '$($res.name)' ($path) - this is the first recorded report"; exit 0 }
    if($OutFile){ [IO.File]::WriteAllText($OutFile,'CONTEXT TRAIL: none on record yet (first recorded report for this client).',(New-Object Text.UTF8Encoding($false))) }
    exit 0
  }
  $txt = Format-Trail $trail $Last ([bool]$ExportNotes)
  Assert-NoCredential $txt
  if($ExportNotes){
    if(-not $OutFile){ Fail '-ExportNotes needs -OutFile' 2 }
    [IO.File]::WriteAllText($OutFile,$txt,(New-Object Text.UTF8Encoding($false)))
    Write-Host "notes -> $OutFile"
  } else { Write-Output $txt }
  exit 0
}
if($Add){
  if(-not $EntryFile -or -not (Test-Path -LiteralPath $EntryFile)){ Fail '-Add needs an existing -EntryFile' 2 }
  $raw=[IO.File]::ReadAllText($EntryFile)
  try { Assert-NoCredential $raw } catch { Fail 'entry file carries a share link or key - refusing' 1 }
  $e=$null; try { $e=$raw | ConvertFrom-Json } catch { Fail "entry file is not valid JSON: $($_.Exception.Message)" 2 }
  if(Test-HasCredProps $e){ Fail 'entry carries a credential-like field - refusing' 1 }
  $bad=@(Test-TrailEntry $e)
  if($bad.Count -gt 0){ Fail ("entry rejected:`n - " + ($bad -join "`n - ")) 2 }
  $old=@($trail.entries | Where-Object { ([string]$_.period -eq [string]$e.period) -and ([string]$_.kind -eq [string]$e.kind) } | Select-Object -First 1)
  $verb='added'
  if($old.Count -and [string]$e.kind -eq 'note' -and -not $ReplaceNote){ $e=[pscustomobject](Merge-NoteEntry $old[0] $e); $verb='merged into the existing' }
  elseif($old.Count){ $verb='replaced' }
  $e | Add-Member -NotePropertyName recordedAt -NotePropertyValue ((Get-Date).ToString('o')) -Force
  $kept=@($trail.entries | Where-Object { -not (([string]$_.period -eq [string]$e.period) -and ([string]$_.kind -eq [string]$e.kind)) })
  $trail.entries=@($kept + @($e))
  if($ReportsDir){ if(-not (Test-Path -LiteralPath $ReportsDir -PathType Container)){ Fail "-ReportsDir '$ReportsDir' is not a folder" 2 }; $trail.reportsDir=(Resolve-Path -LiteralPath $ReportsDir).ProviderPath }
  if(-not (Test-Path -LiteralPath $dir)){ New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  $json = ConvertTo-Json -InputObject $trail -Depth 20
  Assert-NoCredential $json
  $tmp="$path.tmp"
  [IO.File]::WriteAllText($tmp,$json,(New-Object Text.UTF8Encoding($false)))
  if(Test-Path -LiteralPath $path){ [IO.File]::Replace($tmp,$path,"$path.bak") } else { [IO.File]::Move($tmp,$path) }
  Write-Host ("{0} {1} entry for {2} -> {3}" -f $verb, $e.kind, $e.period, $path)
  exit 0
}
