# Offline unit + end-to-end tests for Manage-SwydoContext.ps1 (the context trail and its backfill gate).
# PS 5.1. Run: powershell -File tests\Test-Context.ps1
# EAP=Stop is load-bearing: a dot-source that silently fails must not report "0 failed" and exit 0.
$ErrorActionPreference = 'Stop'
$script:Tool = "$PSScriptRoot\..\skill\scripts\Manage-SwydoContext.ps1"
. $script:Tool -DefineOnly

$script:pass = 0; $script:fail = 0
function Ok($cond,$name){ if($cond){ $script:pass++ } else { $script:fail++; Write-Host "FAIL: $name" } }
function PeriodOf($t,$isName){ $r=Get-PeriodFromText $t $isName; if($r){ return $r.period } else { return $null } }

# ---------- entry validation ----------
Ok (@(Test-TrailEntry ([pscustomobject]@{ period='2026-Q3'; kind='final-sent' })).Count -eq 0) 'valid quarter entry'
Ok (@(Test-TrailEntry ([pscustomobject]@{ period='2026-13'; kind='report' })).Count -gt 0) 'month 13 rejected'
Ok (@(Test-TrailEntry ([pscustomobject]@{ period='2026-10'; kind='draft' })).Count -gt 0) 'unknown kind rejected'
Ok (@(Test-TrailEntry ([pscustomobject]@{ period='2026-10'; kind='report'; followUps=@([pscustomobject]@{ ref='2026-Q3#R2'; status='done' }) })).Count -eq 0) 'quarter follow-up ref accepted'

# ---------- chronological sort: a quarter sits just after its last month, before the next month ----------
$sorted=@(Get-SortedEntries @(
  [pscustomobject]@{ period='2026-09'; kind='final-sent' }, [pscustomobject]@{ period='2026-11'; kind='note' },
  [pscustomobject]@{ period='2026-Q3'; kind='final-sent' }, [pscustomobject]@{ period='2026-10'; kind='final-sent' },
  [pscustomobject]@{ period='2026-11'; kind='report' }) | ForEach-Object { "$($_.period)/$($_.kind)" })
Ok (($sorted -join ',') -eq '2026-11/report,2026-11/note,2026-10/final-sent,2026-Q3/final-sent,2026-09/final-sent') "sort order (got $($sorted -join ','))"

# ---------- open-recommendation rollup ----------
$ents=@(
  [pscustomobject]@{ period='2026-07'; kind='final-sent'; recommendations=@([pscustomobject]@{ id='R1'; text='a' },[pscustomobject]@{ id='R2'; text='b' },[pscustomobject]@{ id='R3'; text='c' }) },
  [pscustomobject]@{ period='2026-07'; kind='report'; recommendations=@([pscustomobject]@{ id='R9'; text='draft only' }) },
  [pscustomobject]@{ period='2026-08'; kind='final-sent'; recommendations=@(); followUps=@([pscustomobject]@{ ref='2026-07#R1'; status='done' },[pscustomobject]@{ ref='2026-07#R2'; status='superseded' },[pscustomobject]@{ ref='2026-07#R3'; status='partly' }) })
$open=@(Get-OpenRecommendations $ents | ForEach-Object { $_.ref })
Ok (($open -join ',') -eq '2026-07#R3') "rollup keeps only partly-done R3, ignores the outranked report entry (got $($open -join ','))"

# ---------- dating a report from its file name / opening lines ----------
Ok ((PeriodOf 'Rentex Q3 2026 Google Ads Report_2026-07-01_2026-09-30.pdf' $true) -eq '2026-Q3') 'named quarter'
Ok ((PeriodOf '2026-Q3-paid-media-report.md' $true) -eq '2026-Q3') 'YYYY-Qn prefix'
Ok ((PeriodOf 'Report_Q3_2026_final.pdf' $true) -eq '2026-Q3') 'underscore-separated quarter'
Ok ((PeriodOf 'Report_October_2026_final.pdf' $true) -eq '2026-10') 'underscore-separated month'
Ok ((PeriodOf '2026-09-google-ads-report.md' $true) -eq '2026-09') 'YYYY-MM prefix'
Ok ($null -eq (PeriodOf '2026-10-07-rentex-google-ads-report.md' $true)) 'a delivery date is not a period'
Ok ((PeriodOf 'Report_2026-08-01_2026-08-31.pdf' $true) -eq '2026-08') 'calendar-month range'
Ok ((PeriodOf 'Report_2026-04-01_2026-06-30.pdf' $true) -eq '2026-Q2') 'calendar-quarter range'
Ok ($null -eq (PeriodOf 'Report_2026-08-03_2026-09-01.pdf' $true)) 'rolling 30-day range is undated'
Ok ($null -eq (PeriodOf 'Mayfield_2026.pdf' $true)) 'month name inside a word is not a month'
$r=Get-PeriodFromText 'Rentex October 2026 Google Ads Report_2026-09-01_2026-09-30-1.pdf' $true
Ok ($r.period -eq '2026-10' -and $r.conflict) 'named month outranks a stale range and flags the conflict'
Ok ((PeriodOf "# Rentex: Google Ads quarterly review, Q3 2026`nJuly was" $false) -eq '2026-Q3') 'quarter in a title outranks a month in the body'

# ---------- gate verdicts (pure) ----------
$v=Get-GateVerdict @() @{} @{} 6
Ok ($v.pass -and @($v.rows).Count -eq 0) 'nothing exists -> PASS (nothing to backfill from)'
$v=Get-GateVerdict @() @{} @{ '2026-11'=@('run\r.md') } 6
Ok ((-not $v.pass) -and $v.rows[0].status -eq 'MISSING') 'archive only, no delivered reports, no trail -> MISSING'
$v=Get-GateVerdict @() @{ '2026-10'=@('oct.pdf') } @{ '2026-11'=@('run\r.md') } 6
Ok ((-not $v.pass) -and (@($v.rows | Where-Object { $_.period -eq '2026-11' })[0].status -eq 'optional')) 'archive-only period is optional when delivered reports exist'
$v=Get-GateVerdict @([pscustomobject]@{ period='2026-11'; kind='report' }) @{ '2026-11'=@('nov.pdf') } @{} 6
Ok ((-not $v.pass) -and $v.rows[0].status -eq 'NEEDS-FINAL-SENT') 'delivered report with only a swydee entry -> NEEDS-FINAL-SENT'
$v=Get-GateVerdict @([pscustomobject]@{ period='2026-11'; kind='note' }) @{ '2026-11'=@('nov.pdf') } @{} 6
Ok ((-not $v.pass) -and $v.rows[0].status -eq 'MISSING') 'a note does not cover a period'
$v=Get-GateVerdict @([pscustomobject]@{ period='2026-11'; kind='final-sent' }) @{ '2026-11'=@('nov.pdf'); '2026-01'=@('jan.pdf') } @{} 1
Ok ($v.pass -and (@($v.rows | Where-Object { $_.period -eq '2026-01' })[0].status -eq 'older')) 'outside the window is older, not blocking'

# ---------- end to end: exit codes, -Add remembers -ReportsDir, gate turns green ----------
$tmp=Join-Path ([IO.Path]::GetTempPath()) ('swydee-ctx-test-' + [guid]::NewGuid().ToString('N'))
$arch=Join-Path $tmp 'archive'; $rep=Join-Path $tmp 'reports'
New-Item -ItemType Directory -Force -Path $arch,$rep | Out-Null
try {
  & powershell -NoProfile -File $script:Tool -Gate -Client 'Acme Test' -ArchiveRoot $arch -ReportsDir $rep | Out-Null
  Ok ($LASTEXITCODE -eq 0) "empty client passes (exit $LASTEXITCODE)"
  [IO.File]::WriteAllText((Join-Path $rep 'Acme October 2026 Report.pdf'),'x')
  [IO.File]::WriteAllText((Join-Path $rep 'Acme October 2026 Report.internal.md'),'x')
  $out=(& powershell -NoProfile -File $script:Tool -Gate -Client 'Acme Test' -ArchiveRoot $arch -ReportsDir $rep) -join "`n"
  Ok ($LASTEXITCODE -eq 3) "delivered report with no trail blocks (exit $LASTEXITCODE)"
  Ok ($out -match '2026-10\s+MISSING' -and $out -notmatch 'internal') 'gate lists the period and skips internal copies'
  $ef=Join-Path $tmp 'e.json'
  [IO.File]::WriteAllText($ef,'{"period":"2026-10","kind":"final-sent","source":"Acme October 2026 Report.pdf","summary":"s","recommendations":[{"id":"R1","text":"t","status":"open"}]}')
  & powershell -NoProfile -File $script:Tool -Add -Client 'Acme Test' -ArchiveRoot $arch -EntryFile $ef -ReportsDir $rep | Out-Null
  Ok ($LASTEXITCODE -eq 0) 'add succeeds'
  $out=(& powershell -NoProfile -File $script:Tool -Gate -Client 'Acme Test' -ArchiveRoot $arch) -join "`n"
  Ok ($LASTEXITCODE -eq 0) "gate passes after backfill, using the remembered folder (exit $LASTEXITCODE)"
  Ok ($out -match 'remembered in the trail') 'reports folder came from the trail'
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

# ======== review fold-in (2026-12-08-review-aPrevPass-1) ========
function New-TEnt($h){ return [pscustomobject]$h }
function New-TRec($id,$t){ return (New-TEnt @{ id=$id; text=$t }) }
function New-TFu($ref,$st){ return (New-TEnt @{ ref=$ref; status=$st }) }
$H=[char]35   # '#', kept out of string literals for the source-hygiene scanner

# ---------- validation: ids a follow-up can name, notes without recommendations ----------
foreach($bad in @('Rec1','r1','1','R1a','A')){ Ok (@(Test-TrailEntry (New-TEnt @{ period='2026-10'; kind='report'; recommendations=@((New-TRec $bad 't')) })).Count -gt 0) "recommendation id '$bad' rejected" }
Ok (@(Test-TrailEntry (New-TEnt @{ period='2026-10'; kind='report'; recommendations=@((New-TRec 'R1' 'a'),(New-TRec 'R1' 'b')) })).Count -gt 0) 'duplicate recommendation id rejected'
Ok (@(Test-TrailEntry (New-TEnt @{ period='2026-10'; kind='note'; recommendations=@((New-TRec 'R1' 'a')) })).Count -gt 0) 'a note carrying recommendations is rejected'
Ok (@(Test-TrailEntry (New-TEnt @{ period='2026-11'; kind='report'; followUps=@((New-TFu "2026-10$($H)D1" 'done')) })).Count -eq 0) 'data-issue follow-up ref accepted'
Ok (@(Test-TrailEntry (New-TEnt @{ period='2026-10'; kind='report'; dataIssues=@((New-TEnt @{ id='X1'; text='t' })) })).Count -gt 0) 'data issue id must be D<n>'
Ok (@(Test-TrailEntry (New-TEnt @{ period='2026-10'; kind='report'; sourceFiles=@('reports\x.pdf') })).Count -gt 0) 'sourceFiles must be bare file names'

# ---------- rollup: newest follow-up wins, best-ranked entry wins within a period ----------
$base=New-TEnt @{ period='2026-10'; kind='final-sent'; recommendations=@((New-TRec 'R1' 'a')) }
$open=@(Get-OpenRecommendations @($base,(New-TEnt @{ period='2026-11'; kind='report'; followUps=@((New-TFu "2026-10$($H)R1" 'done')) }),(New-TEnt @{ period='2026-11'; kind='final-sent'; followUps=@((New-TFu "2026-10$($H)R1" 'not-done')) })))
Ok ($open.Count -eq 1) "the analyst's final-sent outranks swydee's draft for the same period (open=$($open.Count))"
$open=@(Get-OpenRecommendations @($base,(New-TEnt @{ period='2026-11'; kind='final-sent'; followUps=@((New-TFu "2026-10$($H)R1" 'done')) }),(New-TEnt @{ period='2026-12'; kind='final-sent'; followUps=@((New-TFu "2026-10$($H)R1" 'not-done')) })))
Ok ($open.Count -eq 1) 'a later not-done re-opens an earlier done'
$iss=@(Get-OpenDataIssues @((New-TEnt @{ period='2026-10'; kind='report'; dataIssues=@((New-TEnt @{ text='outage'; status='open' })) }),(New-TEnt @{ period='2026-10'; kind='final-sent'; dataIssues=@((New-TEnt @{ text='outage'; status='resolved' })) })))
Ok ($iss.Count -eq 0) "same-period final-sent decides a data issue's status (got $($iss.Count))"
$iss=@(Get-OpenDataIssues @((New-TEnt @{ period='2026-10'; kind='final-sent'; dataIssues=@((New-TEnt @{ id='D1'; text='outage'; status='open' })) }),(New-TEnt @{ period='2026-11'; kind='report'; followUps=@((New-TFu "2026-10$($H)D1" 'done')) })))
Ok ($iss.Count -eq 0) 'a later follow-up closes an earlier data issue by id'
$iss=@(Get-OpenDataIssues @((New-TEnt @{ period='2026-11'; kind='report'; dataIssues=@((New-TEnt @{ text='a' })) }),(New-TEnt @{ period='2026-11'; kind='note'; dataIssues=@((New-TEnt @{ text='b' })) })))
Ok ($iss.Count -eq 2) 'note issues are listed beside the report entry issues'
$mg=Merge-NoteEntry (New-TEnt @{ period='2026-11'; kind='note'; source='s1'; accountFacts=@((New-TEnt @{ text='f1' })) }) (New-TEnt @{ period='2026-11'; kind='note'; source='s2'; accountFacts=@((New-TEnt @{ text='f1' }),(New-TEnt @{ text='f2' })) })
Ok (@($mg.accountFacts).Count -eq 2 -and $mg.source -eq 's1; s2') 'a second note merges into the first, de-duplicated'

# ---------- dating: the title first, case-sensitive month-only fallback ----------
$tp=Join-Path ([IO.Path]::GetTempPath()) ('swydee-ctx-date-' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Force -Path $tp | Out-Null
try {
  $f1=Join-Path $tp '2026-12-02-acme-google-ads-report.md'; [IO.File]::WriteAllText($f1, ($H + " Acme: what may change in paid search`n`nBody."))
  $r=Get-FilePeriod (Get-Item -LiteralPath $f1); Ok (-not $r -or $r.period -ne '2026-05') "the verb 'may' in a title is not May (got $(if($r){$r.period}else{'undated'}))"
  $f2=Join-Path $tp 'acme-review.md'; [IO.File]::WriteAllText($f2, ($H + " Rentex: Google Ads review, November 2026`n`nWe are on track for the Q4 2026 target."))
  $r=Get-FilePeriod (Get-Item -LiteralPath $f2); Ok ($r -and $r.period -eq '2026-11') "the title's month outranks a quarter in the body (got $(if($r){$r.period}))"
  $f3=Join-Path $tp '2026-11-11-22-02-43-acme-report.md'; [IO.File]::WriteAllText($f3, ($H + " Acme - October performance review`n`nText."))
  $r=Get-FilePeriod (Get-Item -LiteralPath $f3); Ok ($r -and $r.period -eq '2026-10' -and $r.conflict) 'month-only title takes the year from the delivery date and is flagged'
} finally { Remove-Item -LiteralPath $tp -Recurse -Force -ErrorAction SilentlyContinue }

# ---------- verdict: undelivered archive runs never push a delivered period out of the window ----------
$arc=@{}; foreach($m in 6..11){ $arc[('2026-{0:00}' -f $m)]=@('run\r.md') }
$v=Get-GateVerdict @() @{ '2026-05'=@('Acme May 2026.pdf') } $arc 6
Ok ((-not $v.pass) -and (@($v.rows | Where-Object { $_.period -eq '2026-05' })[0].status -eq 'MISSING')) 'a delivered period is required even behind six archive-only periods'

# ---------- credential pattern variants ----------
foreach($u in @('https://swy.do/shares/KEY123','https://swy.do:443/shares/KEY123','https://swy.do//shares/KEY123','https://swy.do/./shares/KEY123','swy.do\/shares\/KEY123')){
  $threw=$false; try { Assert-NoCredential "x $u y" } catch { $threw=$true }; Ok $threw "credential pattern catches $u" }

# ---------- end to end: the gate's blocking reasons, read-only modes, merge/replace ----------
$tmp=Join-Path ([IO.Path]::GetTempPath()) ('swydee-ctx-test2-' + [guid]::NewGuid().ToString('N'))
$arch=Join-Path $tmp 'archive'; $rep=Join-Path $tmp 'reports'; $cwd=Join-Path $tmp 'cwd'
New-Item -ItemType Directory -Force -Path $arch,$rep,$cwd | Out-Null
$oldCwd=[Environment]::CurrentDirectory; [Environment]::CurrentDirectory=$cwd   # child processes start here, with no .\reports
function Ctx { $ErrorActionPreference='Continue'; $o=(& powershell -NoProfile -File $script:Tool @args 2>&1) -join "`n"; return @{ out=$o; code=$LASTEXITCODE } }
try {
  $g=Ctx -Gate -Client 'Acme Test' -ArchiveRoot $arch
  Ok ($g.code -eq 3 -and $g.out -match 'no delivered-reports folder') "no reports folder blocks (exit $($g.code))"
  $g=Ctx -Gate -Client 'Acme Test' -ArchiveRoot $arch -NoReportsDir
  Ok ($g.code -eq 0) "-NoReportsDir lets the archive alone decide (exit $($g.code))"
  $ghost=Join-Path $tmp 'never-created'
  $g=Ctx -Gate -Client 'Acme Test' -ArchiveRoot $ghost -NoReportsDir
  Ok (-not (Test-Path -LiteralPath $ghost)) '-Gate does not create the archive root'
  $g=Ctx -Add -ClientId 'zzz999' -ArchiveRoot $arch -EntryFile (Join-Path $tmp 'none.json')
  Ok ($g.code -eq 2 -and $g.out -match 'not in the archive registry') "an unregistered -ClientId without a name is refused (exit $($g.code))"
  [IO.File]::WriteAllText((Join-Path $rep 'Acme_final_report.pdf'),'x')
  $g=Ctx -Gate -Client 'Acme Test' -ArchiveRoot $arch -ReportsDir $rep
  Ok ($g.code -eq 3 -and $g.out -match 'could not be dated') "an undated delivered file blocks (exit $($g.code))"
  $ef=Join-Path $tmp 'n.json'
  [IO.File]::WriteAllText($ef,'{"period":"2026-11","kind":"note","source":"user","accountFacts":[{"text":"f1"}],"sourceFiles":["Acme_final_report.pdf"]}')
  $g=Ctx -Add -Client 'Acme Test' -ArchiveRoot $arch -EntryFile $ef -ReportsDir $rep
  Ok ($g.code -eq 0) 'note naming the undated file is added'
  $g=Ctx -Gate -Client 'Acme Test' -ArchiveRoot $arch
  Ok ($g.code -eq 0) "a file named in sourceFiles is accounted for (exit $($g.code))"
  [IO.File]::WriteAllText($ef,'{"period":"2026-11","kind":"note","source":"user later","accountFacts":[{"text":"f2"}]}')
  $null=Ctx -Add -Client 'Acme Test' -ArchiveRoot $arch -EntryFile $ef
  $slug=Get-ClientSlug (Normalize-ClientName 'Acme Test'); $tf=Join-Path (Join-Path $arch $slug) 'context-trail.json'
  $tj=[IO.File]::ReadAllText($tf) | ConvertFrom-Json; $note=@($tj.entries | Where-Object { $_.kind -eq 'note' })
  Ok ($note.Count -eq 1 -and @($note[0].accountFacts).Count -eq 2) 'a second note for the period merges'
  Ok (Test-Path -LiteralPath "$tf.bak") 'the previous trail is kept as .bak'
  [IO.File]::WriteAllText($ef,'{"period":"2026-10","kind":"final-sent","source":"Acme October 2026 Report.pdf","recommendations":[{"id":"R1","text":"raise budget"}],"dataIssues":[{"id":"D1","text":"outage"}]}')
  $null=Ctx -Add -Client 'Acme Test' -ArchiveRoot $arch -EntryFile $ef
  $g=Ctx -Show -Client 'Acme Test' -ArchiveRoot $arch
  Ok ($g.code -eq 0 -and $g.out -match ('2026-10' + $H + 'R1') -and $g.out -match ('2026-10' + $H + 'D1')) '-Show lists the open recommendation and data issue'
  $nf=Join-Path $tmp 'notes.txt'
  $g=Ctx -ExportNotes -Client 'Acme Test' -ArchiveRoot $arch -OutFile $nf
  Ok ($g.code -eq 0 -and ([IO.File]::ReadAllText($nf) -match 'raise budget')) '-ExportNotes writes the briefing'
  $sd=Join-Path (Join-Path $arch $slug) '2026-12-01-10-00-00'; New-Item -ItemType Directory -Force -Path $sd | Out-Null
  [IO.File]::WriteAllText((Join-Path $sd 'manifest.json'),'{"periodLabel":"2026-09-01..2026-09-30 vs 2026-08-01..2026-08-31","files":[{"name":"r.md","role":"report"}]}')
  $g=Ctx -Gate -Client 'Acme Test' -ArchiveRoot $arch
  Ok ($g.out -match '2026-09\s+MISSING' -and $g.out -match 'archived swydee run') 'archived runs are discovered from their manifests (required: nothing dated was delivered)'
  $raw=[IO.File]::ReadAllText($tf); [IO.File]::WriteAllText($tf, $raw.Replace('"source":  "user','"source":  "https://swy.do:443/shares/KEY123 user'))
  $g=Ctx -List -Client 'Acme Test' -ArchiveRoot $arch
  Ok ($g.code -ne 0 -and $g.out -notmatch 'KEY123') "-List refuses a trail carrying a share link (exit $($g.code))"
} finally { [Environment]::CurrentDirectory=$oldCwd; Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

# ======== -Sync: record delivered reports by comparing them with swydee's archived report (ORCH-aPrevPass-3) ========
$md = @(
  ($H + ' Acme: Google Ads review, November 2026'), '',
  '- **Leads held up.** Search demand fell with the holidays, and we spent less.', '',
  ($H + $H + ' Google Ads'), ($H + $H + $H + ' What happened'),
  '- **Clicks cost more because spend moved into city searches.** The expansion campaign carried most of the spend.',
  '- **Calls send mixed signals.** Calls counted as conversions fell while all phone calls from ads rose.', '',
  ($H + $H + ' Data notes'), '- November has one day fewer than October, so totals move partly with the calendar.', '',
  ($H + $H + ' Since last report'), 'In October we recommended:', '- **Review the Georgia campaign**: partly; spend and cost per click fell.', '',
  ($H + $H + ' Recommendations'), '1. **Release the unspent budget in small, reversible steps**, only to campaigns whose leads are confirmed.',
  ($H + $H + $H + ' What we need from you'), '- November bookings from ad leads, split by calls and quote forms.') -join "`n"
# What a dashboard PDF gives back: its own title, wrapped lines, numbering, page header + footer per page.
$pdfLike = @('Acme | November 2026 Google Ads Report','Nov 1 - 30, 2026 compared to Oct 2 - 31, 2026','',"Here's what happened in November",
  'Leads held up. Search demand fell with the holidays, and we spent less.','Google Ads','What happened',
  'Clicks cost more because spend moved into city searches. The expansion campaign carried most of the',
  'spend.','Calls send mixed signals. Calls counted as conversions fell while all phone calls from ads rose.',
  'Data notes','November has one day fewer than October, so totals move partly with the calendar.',
  'Since last report','In October we recommended:','Review the Georgia campaign: partly; spend and cost per click fell.',
  'Recommendations','1. Release the unspent budget in small, reversible steps, only to campaigns whose leads are',
  'confirmed.','What we need from you','November bookings from ad leads, split by calls and quote forms.','1/3',
  ("`f" + 'Acme | November 2026 Google Ads Report'),'Nov 1 - 30, 2026 compared to Oct 2 - 31, 2026','Impressions Clicks CTR','5,644 1,600 28.35%') -join "`n"
Ok ((ConvertTo-NormText ([string][char]0x201C + '**Done**: x ' + [char]0x2013 + ' y' + [char]0x201D)) -eq '"done: x - y"') 'normalizer: quotes, dashes and emphasis'
Ok ((ConvertTo-NormText "a map-`ndirection request") -eq 'a map-direction request') 'normalizer: a word broken at a hyphen is re-joined'
$c=Compare-SentReport $md $pdfLike
Ok ($c.kept -eq $c.units -and @($c.removed).Count -eq 0 -and @($c.added).Count -eq 0) "a PDF of the report as written: nothing removed or added (kept $($c.kept)/$($c.units), removed $(@($c.removed).Count), added $(@($c.added).Count))"
Ok ((Get-SyncDecision $c).ok) 'as written -> recorded'
Ok ($null -eq (Format-SentEdits $c)) 'as written -> no correction'
$cut = $pdfLike.Replace("Calls send mixed signals. Calls counted as conversions fell while all phone calls from ads rose.`n",'').Replace("Data notes`nNovember has one day fewer than October, so totals move partly with the calendar.`n",'')
$c=Compare-SentReport $md $cut
Ok ((Get-SyncDecision $c).ok -and @($c.removed).Count -eq 2) "cuts outside the recommendations -> still recorded (removed $(@($c.removed).Count))"
$ed=Format-SentEdits $c
Ok ($ed -match "removed from 'Data notes'" -and $ed -match 'Calls send mixed signals') 'the cuts are written up as a correction, with their sections'
$c=Compare-SentReport $md ($pdfLike.Replace('Leads held up. Search demand fell with the holidays, and we spent less.','Leads held up. Search demand fell with the holidays, and we spent less. Our team also rebuilt the landing pages for every city campaign this month.'))
Ok ((Get-SyncDecision $c).ok -and @($c.added).Count -eq 1 -and (Format-SentEdits $c) -match 'rebuilt the landing pages') "a sentence added to the narrative is recorded as an edit (added $(@($c.added).Count))"
$c=Compare-SentReport $md ($pdfLike.Replace('1. Release the unspent budget in small, reversible steps, only to campaigns whose leads are',"1. Hold the budget flat until January and review again with the client's finance team,").Replace("`nconfirmed.`n","`n"))
$dc=Get-SyncDecision $c
Ok ((-not $dc.ok) -and $dc.why -match 'Recommendations') "a changed recommendation is left for a read ($($dc.why))"
$c=Compare-SentReport $md ($pdfLike.Replace('What we need from you',"Also please confirm the new pricing sheet with the sales team before Friday's call. What we need from you"))
Ok (-not (Get-SyncDecision $c).ok) 'text added inside the recommendations is left for a read'
$c=Compare-SentReport $md ($pdfLike.Replace('Review the Georgia campaign: partly; spend and cost per click fell.','Review the Georgia campaign: done; it was paused.'))
Ok (-not (Get-SyncDecision $c).ok) 'a changed follow-up is left for a read'
$c=Compare-SentReport $md "Acme quarterly business review`nA completely different document about something else entirely, with its own findings and charts."
Ok (-not (Get-SyncDecision $c).ok) 'a different report is left for a read'
$c=[ordered]@{ units=4; kept=4; removed=@(); added=@([ordered]@{ text='see https://swy.do/shares/KEY123 for the live dashboard view'; protected=$false }) }
$ed=[string](Format-SentEdits $c)
Ok ($ed -notmatch '(?i)key123' -and $ed -match 'not recorded because the file carries a share link') 'an added passage carrying a share link never reaches the trail'

# ---------- review-2 fold-in: the protected block is compared whole, in order ----------
function Test-Rejects($delivered,$name){ $cc=Compare-SentReport $md $delivered; Ok (-not (Get-SyncDecision $cc).ok) $name }
Test-Rejects ($pdfLike.Replace('1. Release the unspent budget','1. Do not release the unspent budget')) 'words inserted into a recommendation ("Do not") are caught'
Test-Rejects ($pdfLike.Replace('Review the Georgia campaign: partly;','Review the Georgia campaign: done;')) 'a follow-up status word changed (partly -> done) is caught'
Test-Rejects ($pdfLike.Replace('November bookings from ad leads, split by calls and quote forms.',"November bookings from ad leads, split by calls and quote forms.`n2. Launch a new Performance Max campaign for the spring season with its own budget.")) 'a recommendation appended after the block on the same page is caught'
$quoted=$pdfLike.Replace('Leads held up. Search demand fell with the holidays, and we spent less.','Leads held up. Search demand fell with the holidays, and we spent less. Release the unspent budget in small, reversible steps, only to campaigns whose leads are confirmed.').Replace("1. Release the unspent budget in small, reversible steps, only to campaigns whose leads are`nconfirmed.`n",'')
Test-Rejects $quoted 'a recommendation deleted from its section but quoted in the summary is caught'
$md3=$md.Replace(($H + $H + ' Recommendations'),($H + $H + $H + ' Recommendations'))
$cc=Compare-SentReport $md3 ($pdfLike.Replace('1. Release the unspent budget','1. Freeze the unspent budget'))
Ok (-not (Get-SyncDecision $cc).ok) 'a Recommendations heading at H3 is protected too'
$md4=$md.Replace(($H + $H + ' Recommendations'),($H + $H + ' Recommendation'))
$cc=Compare-SentReport $md4 ($pdfLike.Replace('Recommendations','Recommendation').Replace('1. Release the unspent budget','1. Freeze the unspent budget'))
Ok (-not (Get-SyncDecision $cc).ok) 'a singular Recommendation heading is protected'
$its=Split-ReportItems ($md.Replace(($H + $H + ' Recommendations'),($H + $H + ' 3. Recommendations')))
Ok ((Get-ProtectedText $its) -match '^since last report .* recommendations release') 'a numbered heading is matched without its number'
Ok (Test-LooseCredential 'see https://swy.do/<wbr>shares/<wbr>KEY123 today') 'a link split by tags is a share link'
Ok (Test-LooseCredential "https://swy.`ndo/shares/`nKEY123") 'a link split by line breaks is a share link'
Ok (Test-LooseCredential ('https://swy.do/' + [char]0x200B + 'shares/KEY123')) 'a link split by an invisible character is a share link'
Ok (Test-LooseCredential "app.swydo.com/g/`nAbCdEfGh12/reports/x") 'a split /g/ link is a share link'
Ok (-not (Test-LooseCredential 'Powered by Swydo. Generated on 1 December 2026.')) 'the Swydo name alone is not a share link'

# ---------- end to end: -Sync records, the gate passes, a second run changes nothing ----------
$tmp=Join-Path ([IO.Path]::GetTempPath()) ('swydee-ctx-sync-' + [guid]::NewGuid().ToString('N'))
$arch=Join-Path $tmp 'archive'; $rep=Join-Path $tmp 'reports'
New-Item -ItemType Directory -Force -Path $arch,$rep | Out-Null
try {
  $slug=Get-ClientSlug (Normalize-ClientName 'Acme Test'); $cd=Join-Path $arch $slug
  function New-TRun($stamp,$label){ $sd=Join-Path $cd $stamp; New-Item -ItemType Directory -Force -Path $sd | Out-Null
    [IO.File]::WriteAllText((Join-Path $sd 'manifest.json'),('{"periodLabel":"' + $label + '","files":[{"name":"r.md","role":"report"}]}'))
    [IO.File]::WriteAllText((Join-Path $sd 'r.md'),$md) }
  New-TRun '2026-12-02-10-00-00' '2026-11-01..2026-11-30 vs 2026-10-01..2026-10-31'
  New-TRun '2026-11-02-10-00-00' '2026-10-01..2026-10-31 vs 2026-09-01..2026-09-30'
  New-TRun '2026-10-02-10-00-00' '2026-09-01..2026-09-30 vs 2026-08-01..2026-08-31'
  $ef=Join-Path $tmp 'e.json'
  foreach($per in '2026-11','2026-10','2026-09'){
    [IO.File]::WriteAllText($ef,('{"period":"' + $per + '","kind":"report","source":"swydee run","summary":"s","recommendations":[{"id":"R1","text":"release budget","status":"open"}],"dataIssues":[{"id":"D1","text":"calls"}]}'))
    $g=Ctx -Add -Client 'Acme Test' -ArchiveRoot $arch -EntryFile $ef -ReportsDir $rep; Ok ($g.code -eq 0) "report entry $per added" }
  [IO.File]::WriteAllText((Join-Path $rep 'Acme November 2026 Report.md'),$cut)
  [IO.File]::WriteAllText((Join-Path $rep 'Acme October 2026 Report.md'),($pdfLike.Replace('1. Release the unspent budget in small, reversible steps, only to campaigns whose leads are',"1. Hold the budget flat until January and review again with the client's finance team,")))
  $g=Ctx -Gate -Client 'Acme Test' -ArchiveRoot $arch
  Ok ($g.code -eq 3 -and $g.out -match 'First run Manage-SwydoContext.ps1 -Sync') "before -Sync the gate blocks and points at -Sync (exit $($g.code))"
  $g=Ctx -Sync -Client 'Acme Test' -ArchiveRoot $arch
  Ok ($g.code -eq 3) "-Sync exits 3 while a file needs a read (exit $($g.code))"
  Ok ($g.out -match 'Acme November 2026 Report.md: recorded as final-sent for 2026-11') '-Sync records the November file sent with cuts'
  Ok ($g.out -match 'Acme October 2026 Report.md \(2026-10\): its recommendations or follow-ups differ' -and $g.out -match 'lines not found as written' -and $g.out -match 'Release the unspent budget') '-Sync leaves the October file with a changed recommendation for a read, showing swydee''s lines it could not find'
  $tf=Join-Path $cd 'context-trail.json'; $tj=[IO.File]::ReadAllText($tf) | ConvertFrom-Json
  $fs=@($tj.entries | Where-Object { $_.kind -eq 'final-sent' })
  Ok ($fs.Count -eq 1 -and $fs[0].period -eq '2026-11' -and @($fs[0].sourceFiles)[0] -eq 'Acme November 2026 Report.md') 'one final-sent entry, for November, naming the file'
  Ok (@($fs[0].recommendations)[0].id -eq 'R1' -and @($fs[0].dataIssues)[0].id -eq 'D1' -and (@($fs[0].corrections)[-1].text -match "removed from 'Data notes'")) 'the entry carries swydee''s recommendations and ids, plus the cuts as a correction'
  $g=Ctx -Gate -Client 'Acme Test' -ArchiveRoot $arch
  Ok ($g.code -eq 3 -and $g.out -match '2026-11\s+covered' -and $g.out -match '2026-10\s+NEEDS-FINAL-SENT') "the gate now covers November and still blocks on October (exit $($g.code))"
  $g=Ctx -Sync -Client 'Acme Test' -ArchiveRoot $arch
  Ok ($g.out -match '0 period\(s\) recorded' -and $g.out -match '1 file\(s\) already on record') 'a second -Sync changes nothing'
  # PDF through pdftotext (a stand-in that copies a fixture to the output path)
  $fk=Join-Path $tmp 'tool'; New-Item -ItemType Directory -Force -Path $fk | Out-Null
  [IO.File]::WriteAllText((Join-Path $fk 'fixture.txt'),$pdfLike,(New-Object Text.UTF8Encoding($false)))
  $cs='using System; using System.IO; public static class P { public static int Main(string[] a){ File.Copy(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"fixture.txt"), a[a.Length-1], true); return 0; } }'
  Add-Type -TypeDefinition $cs -OutputAssembly (Join-Path $fk 'pdftotext.exe') -OutputType ConsoleApplication
  [IO.File]::WriteAllText((Join-Path $rep 'Acme September 2026 Report.pdf'),'%PDF-1.4 stand-in')
  $g=Ctx -Sync -Client 'Acme Test' -ArchiveRoot $arch -PdfToText (Join-Path $fk 'pdftotext.exe')
  Ok ($g.out -match 'Acme September 2026 Report.pdf: recorded as final-sent for 2026-09') "a PDF is read through pdftotext and recorded ($($g.code))"
  $g=Ctx -Sync -Client 'Acme Test' -ArchiveRoot $arch -PdfToText (Join-Path $tmp 'no-such-tool.exe')
  Ok ($g.code -eq 2) "a -PdfToText path that does not exist is refused (exit $($g.code))"
  [IO.File]::WriteAllText((Join-Path $fk 'pdftotext.cmd'),'@echo off')
  $g=Ctx -Sync -Client 'Acme Test' -ArchiveRoot $arch -PdfToText (Join-Path $fk 'pdftotext.cmd')
  Ok ($g.code -eq 2) "a .cmd shim is refused as -PdfToText (exit $($g.code))"
  $g=Ctx -Sync -Client 'Acme Test' -ArchiveRoot $arch -Window 0
  Ok ($g.code -eq 2) "-Sync refuses -Window 0 (exit $($g.code))"
  [IO.File]::WriteAllText((Join-Path $rep 'Acme August 2026 Report.doc'),'binary')
  [IO.File]::WriteAllText($ef,'{"period":"2026-08","kind":"report","source":"swydee run","recommendations":[{"id":"R1","text":"r"}]}'); $null=Ctx -Add -Client 'Acme Test' -ArchiveRoot $arch -EntryFile $ef
  $g=Ctx -Sync -Client 'Acme Test' -ArchiveRoot $arch
  Ok ($g.out -match 'Acme August 2026 Report.doc \(2026-08\):.*(cannot be read automatically|no archived swydee report)') 'a file it cannot read or compare is left for a read'
  $g=Ctx -Sync -Client 'Nobody Test' -ArchiveRoot $arch
  Ok ($g.code -eq 3 -and $g.out -match 'no delivered-reports folder known') "-Sync without a known folder records nothing and says so (exit $($g.code))"
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

# ---------- review-2 fold-in, end to end: which run, several copies, split links, .docx ----------
$tmp=Join-Path ([IO.Path]::GetTempPath()) ('swydee-ctx-sync2-' + [guid]::NewGuid().ToString('N'))
$arch=Join-Path $tmp 'archive'; $rep=Join-Path $tmp 'reports'
New-Item -ItemType Directory -Force -Path $arch,$rep | Out-Null
try {
  $slug=Get-ClientSlug (Normalize-ClientName 'Zed Test'); $cd=Join-Path $arch $slug
  function New-ZRun($stamp,$label,$text){ $sd=Join-Path $cd $stamp; New-Item -ItemType Directory -Force -Path $sd | Out-Null
    [IO.File]::WriteAllText((Join-Path $sd 'manifest.json'),('{"periodLabel":"' + $label + '","files":[{"name":"r.md","role":"report"}]}'))
    [IO.File]::WriteAllText((Join-Path $sd 'r.md'),$text) }
  $mdB=$md.Replace('Release the unspent budget in small, reversible steps','Pause the Georgia campaign until its leads are confirmed')
  New-ZRun '2026-12-03-10-00-00' '2026-11-01..2026-11-30 vs 2026-10-01..2026-10-31' $mdB
  New-ZRun '2026-12-02-10-00-00' '2026-11-01..2026-11-30 vs 2026-10-01..2026-10-31' $md
  $ef=Join-Path $tmp 'e.json'
  [IO.File]::WriteAllText($ef,'{"period":"2026-11","kind":"report","source":"swydee run","recommendations":[{"id":"R1","text":"pause georgia"}]}')
  $null=Ctx -Add -Client 'Zed Test' -ArchiveRoot $arch -EntryFile $ef -ReportsDir $rep
  [IO.File]::WriteAllText((Join-Path $rep 'Zed November 2026 Report.md'),$pdfLike)
  $g=Ctx -Sync -Client 'Zed Test' -ArchiveRoot $arch
  Ok ($g.code -eq 3 -and $g.out -match 'make different recommendations and the report entry does not name its run') "two runs with different recommendations and no archiveRun -> a read (exit $($g.code))"
  [IO.File]::WriteAllText($ef,'{"period":"2026-11","kind":"report","source":"swydee run","archiveRun":"2026-12-03-10-00-00","recommendations":[{"id":"R1","text":"pause georgia"}]}')
  $null=Ctx -Add -Client 'Zed Test' -ArchiveRoot $arch -EntryFile $ef
  $g=Ctx -Sync -Client 'Zed Test' -ArchiveRoot $arch
  Ok ($g.code -eq 3 -and $g.out -match 'recommendations or follow-ups differ') "the file is compared only with the run the entry names, not the best match (exit $($g.code))"
  [IO.File]::WriteAllText($ef,'{"period":"2026-11","kind":"report","source":"swydee run","archiveRun":"2026-12-02-10-00-00","recommendations":[{"id":"R1","text":"release budget"}]}')
  $null=Ctx -Add -Client 'Zed Test' -ArchiveRoot $arch -EntryFile $ef
  [IO.File]::WriteAllText((Join-Path $rep 'Zed November 2026 Report.html'),('<html><body><p>' + $pdfLike.Replace('1. Release the unspent budget','1. Freeze the unspent budget').Replace("`n",'</p><p>') + '</p></body></html>'))
  $g=Ctx -Sync -Client 'Zed Test' -ArchiveRoot $arch
  $tf=Join-Path $cd 'context-trail.json'; $tj=[IO.File]::ReadAllText($tf) | ConvertFrom-Json
  Ok ($g.code -eq 3 -and @($tj.entries | Where-Object { $_.kind -eq 'final-sent' }).Count -eq 0) "a matching .md copy does not outvote an .html copy with a changed recommendation (exit $($g.code))"
  Remove-Item -LiteralPath (Join-Path $rep 'Zed November 2026 Report.html')
  [IO.File]::WriteAllText((Join-Path $rep 'Zed November 2026 Report.html'),('<html><body><p>' + $pdfLike.Replace('Leads held up.','Leads held up. Open your dashboard at https://swy.do/<wbr>shares/<wbr>KEY123 any time you like this month.').Replace("`n",'</p><p>') + '</p></body></html>'))
  $g=Ctx -Sync -Client 'Zed Test' -ArchiveRoot $arch
  $raw2=[IO.File]::ReadAllText($tf)
  Ok ($g.code -eq 0 -and $raw2 -notmatch '(?i)key123' -and $g.out -notmatch '(?i)key123') "a split share link in the sent file reaches neither the trail nor the output (exit $($g.code))"
  $tj=$raw2 | ConvertFrom-Json; $fs=@($tj.entries | Where-Object { $_.kind -eq 'final-sent' })
  Ok ($fs.Count -eq 1 -and @($fs[0].sourceFiles).Count -eq 2 -and @($fs[0].sourceFiles)[0] -eq 'Zed November 2026 Report.html' -and $fs[0].archiveRun -eq '2026-12-02-10-00-00') 'both copies are named, the sent copy first, with the run compared'
  # .docx: tracked deletions are not sent text
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $dx=Join-Path $tmp 'Zed October 2026 Report.docx'
  $zz=[IO.Compression.ZipFile]::Open($dx,'Create'); try { $en=$zz.CreateEntry('word/document.xml'); $sw=New-Object IO.StreamWriter($en.Open()); try { $sw.Write('<w:document><w:body><w:p><w:r><w:t>Kept words.</w:t></w:r></w:p><w:p><w:del w:id="1"><w:r><w:delText>Deleted recommendation text.</w:delText></w:r></w:del></w:p></w:body></w:document>') } finally { $sw.Dispose() } } finally { $zz.Dispose() }
  $dt=Get-DeliveredText (Get-Item -LiteralPath $dx) $null
  Ok ($dt.text -match 'Kept words' -and $dt.text -notmatch 'Deleted recommendation') 'tracked deletions in a .docx are not read as sent text'
  $bad=@(Test-TrailEntry (New-TEnt @{ period='2026-11'; kind='report'; archiveRun='../x' }))
  Ok ($bad.Count -gt 0) 'archiveRun must be an archive folder name'
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host "Test-Context: $script:pass passed, $script:fail failed"
if($script:fail -gt 0){ exit 1 }
