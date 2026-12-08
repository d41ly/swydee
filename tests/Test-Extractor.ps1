<#
.SYNOPSIS
  Offline unit tests for Get-SwydoReport.ps1 - dot-sources the real functions via -DefineOnly
  (no network) and exercises the schema-v2 branches that a Google+Facebook report can't trigger:
  provider-scoped units, universal _micros$, collision-safe row keys, manual-KPI decoupling,
  unknown-kind classification, null-safety. Run: .\tests\Test-Extractor.ps1
#>
$ErrorActionPreference = "Stop"
. "$PSScriptRoot\..\skill\scripts\Get-SwydoReport.ps1" -DefineOnly    # loads the REAL functions, runs nothing
$script:secMap = @{ s1 = "Section 1" }

$pass=0; $fail=0
function Assert($cond,$msg){ if($cond){ $script:pass++ } else { $script:fail++; Write-Host "  FAIL: $msg" -ForegroundColor Red } }
function W([pscustomobject]$widget){ [pscustomobject]@{ data = [pscustomobject]@{ widget = $widget } } }
function Node($cells,$compare,$flags){ $n=[pscustomobject]@{ cells=$cells; compareCells=$compare; meta=$null; isTotals=$false; isSubtotals=$false }; if($flags){$n.isTotals=$flags.t; $n.isSubtotals=$flags.s}; [pscustomobject]@{ node=$n } }
function FieldsConn($items){ [pscustomobject]@{ edges = @($items | ForEach-Object { [pscustomobject]@{ node=$_ } }) } }

Write-Host "== Unit-Of =="
$uz = @{
 'google-adwords:cost_micros'='micros'; 'google-adwords:average_cpc'='micros'; 'google-adwords:average_cpm'='micros'
 'google-adwords:cost_per_conversion'='micros'; 'facebook-ads:spend'='micros'; 'facebook-ads:cpc'='micros'
 'facebook-ads:costPerActionType::link_click'='micros'; 'facebook-ads:ctrLink'='fraction'; 'facebook-ads:ctr'='fraction'
 'google-adwords:ctr'='fraction'; 'google-adwords:conversion_rate'='fraction'; 'google-adwords:interaction_rate'='fraction'
 'google-adwords:video_view_rate'='fraction'; 'google-adwords:search_impression_share'='fraction'; 'google-adwords:search_lost_is_budget'='fraction'
 'google-adwords:impressions'=$null; 'google-adwords:clicks'=$null; 'facebook-ads:reach'=$null
 'bing-ads:spend'=$null; 'linkedin-ads:cpc'=$null; 'tiktok-ads:spend'=$null; 'google-analytics-4:cpc'=$null; 'pinterest:cpm'=$null
 'x:exchange_rate'=$null; 'ga4:events_per_session_rate'=$null
 'google-analytics-4:engagement_time_micros'='micros'; 'google-adwords:conversions_value_micros'='micros'; 'shopify:total_sales_micros'='micros'
}
foreach($k in $uz.Keys){ $g=Unit-Of $k; Assert ($g -eq $uz[$k]) "Unit-Of('$k') => '$g' expected '$($uz[$k])'" }
Assert ((Unit-Of $null) -eq $null) "Unit-Of(null) => null"

Write-Host "== Uniq-Key =="
$m=[ordered]@{}
$k1=Uniq-Key $m 'Clicks' 'google-adwords:clicks' 0; $m[$k1]=1; Assert ($k1 -eq 'Clicks') "first Clicks => 'Clicks'"
$k2=Uniq-Key $m 'Clicks' 'facebook-ads:clicks' 1; $m[$k2]=1; Assert ($k2 -eq 'Clicks [facebook-ads:clicks]') "dup name diff id => id-suffixed"
$k3=Uniq-Key $m 'Clicks' 'facebook-ads:clicks' 2; $m[$k3]=1; Assert ($k3 -eq 'Clicks [facebook-ads:clicks #2]') "dup name+id => index-suffixed"
$kn=Uniq-Key $m $null 'p:x' 4; Assert ($kn -eq 'p:x') "null name => id"
$kz=Uniq-Key $m $null $null 7; Assert ($kz -eq 'col7') "null name+id => col<idx>"

Write-Host "== Normalize: manual KPI (source null) =="
$mk = W ([pscustomobject]@{ visual=@{id='KPI'}; displayOptions=[pscustomobject]@{title=$null}; source=$null; manualKpiOptions=[pscustomobject]@{value=42; compareValue=30}; content=$null; target=$null; comparisonFormat='ABSOLUTE'; dims=$null; metrics=$null; data=[pscustomobject]@{edges=@()} })
$r = Normalize-Widget @{id='w1';visual='KPI';section='s1'} $mk
Assert ($r.kind -eq 'manualKpi') "manual KPI kind => manualKpi (got '$($r.kind)')"
Assert ($r.manualKpi.value -eq 42 -and $r.manualKpi.compareValue -eq 30) "manual KPI value emitted"
Assert ($null -ne $r.raw) "raw present on manualKpi"

Write-Host "== Normalize: manual + source KPI (decoupled) =="
$src=[pscustomobject]@{ parts=@([pscustomobject]@{ provider=[pscustomobject]@{id='google-adwords';name='Google Ads'} }) }
$ms = W ([pscustomobject]@{ visual=@{id='KPI'}; displayOptions=[pscustomobject]@{title=$null}; source=$src; manualKpiOptions=[pscustomobject]@{value=99; compareValue=$null}; content=$null; target=$null; comparisonFormat='ABSOLUTE'; dims=$null; metrics=$null; data=[pscustomobject]@{edges=@()} })
$r = Normalize-Widget @{id='w2';visual='KPI';section='s1'} $ms
Assert ($r.kind -eq 'data') "manual+source => kind data"
Assert ($r.manualKpi.value -eq 99) "manual+source => manualKpi STILL emitted (decoupled)"

Write-Host "== Normalize: unknown visual (source null, not text) =="
$uk = W ([pscustomobject]@{ visual=@{id='IMAGE'}; displayOptions=[pscustomobject]@{title=$null}; source=$null; manualKpiOptions=$null; content=$null; target=$null })
$r = Normalize-Widget @{id='w3';visual='IMAGE';section='s1'} $uk
Assert ($r.kind -eq 'unknown') "IMAGE/no-source => kind unknown (got '$($r.kind)')"
Assert ($null -ne $r.raw) "raw present on unknown"

Write-Host "== Normalize: null widget (error) =="
$r = Normalize-Widget @{id='w4';visual='KPI';section='s1'} (W $null)
Assert ($r.kind -eq 'unknown' -and $null -eq $r.raw) "null widget => kind unknown, raw null, no throw"

Write-Host "== Normalize: metric name collision (blended Clicks) =="
$mets = FieldsConn @([pscustomobject]@{name='Clicks';id='google-adwords:clicks'}, [pscustomobject]@{name='Clicks';id='facebook-ads:clicks'})
$node = Node @(100,250) $null $null
$bl = W ([pscustomobject]@{ visual=@{id='TABLE'}; displayOptions=[pscustomobject]@{title=$null}; source=$src; manualKpiOptions=$null; comparisonFormat='ABSOLUTE'; content=$null; target=$null; dims=$null; metrics=$mets; data=[pscustomobject]@{edges=@($node)} })
$r = Normalize-Widget @{id='w5';visual='TABLE';section='s1'} $bl
$mm = $r.rows[0].metrics
Assert ($mm.Keys.Count -eq 2) "blended Clicks => 2 distinct metric keys (got $($mm.Keys.Count))"
Assert ($mm['Clicks'].current -eq 100 -and $mm['Clicks [facebook-ads:clicks]'].current -eq 250) "both Clicks values survive (no overwrite)"

Write-Host "== Normalize: dimension name collision =="
$dimConnC = FieldsConn @([pscustomobject]@{name='Campaign';id='g:campaign'}, [pscustomobject]@{name='Campaign';id='f:campaign'})
$objA=[pscustomobject]@{campaign_id='1';campaign_name='Alpha'}; $objB=[pscustomobject]@{campaign_id='2';campaign_name='Beta'}
$node2 = Node @($objA,$objB,7) $null $null
$dc = W ([pscustomobject]@{ visual=@{id='TABLE'}; displayOptions=[pscustomobject]@{title=$null}; source=$src; manualKpiOptions=$null; comparisonFormat='ABSOLUTE'; content=$null; target=$null; dims=$dimConnC; metrics=(FieldsConn @([pscustomobject]@{name='Clicks';id='google-adwords:clicks'})); data=[pscustomobject]@{edges=@($node2)} })
$r = Normalize-Widget @{id='w6';visual='TABLE';section='s1'} $dc
$dd = $r.rows[0].dimensions
Assert ($dd.Keys.Count -eq 2) "dup Campaign dims => 2 keys (got $($dd.Keys.Count))"
Assert ($dd['Campaign'] -eq 'Alpha' -and $dd['Campaign [f:campaign]'] -eq 'Beta') "both Campaign dim labels survive"

Write-Host "== ANLZ-aUniformLattice-2 P1: additive schema-v3 keys =="
# Get-UniqKeySeq must reproduce the sequence the untouched row loop writes.
$seqDup = Get-UniqKeySeq @([pscustomobject]@{name='Clicks';id='google-adwords:clicks'}, [pscustomobject]@{name='Clicks';id='facebook-ads:clicks'})
Assert ($seqDup.Count -eq 2) "P1 Get-UniqKeySeq returns one key per item"
Assert ($seqDup[0] -eq 'Clicks' -and $seqDup[1] -eq 'Clicks [facebook-ads:clicks]') "P1 dup display name => two DIFFERENT cellKeys"
$seqEmpty = Get-UniqKeySeq @([pscustomobject]@{name=$null;id=$null})
Assert ($seqEmpty[0] -eq 'col0') "P1 empty name+id => Uniq-Key col<idx> fallback"

# AC1/AC2: the emitted cellKey is the key the row map actually uses.
$r = Normalize-Widget @{id='w5b';visual='TABLE';section='s1'} $bl $null 0
Assert ($r.metrics[0].cellKey -eq 'Clicks' -and $r.metrics[1].cellKey -eq 'Clicks [facebook-ads:clicks]') "P1 AC1 cellKey emitted per metric"
Assert ($r.rows[0].metrics.Contains($r.metrics[0].cellKey) -and $r.rows[0].metrics.Contains($r.metrics[1].cellKey)) "P1 AC1 every cellKey addresses a real row-map key"
Assert ($r.metrics[0].providerId -eq 'google-adwords' -and $r.metrics[1].providerId -eq 'facebook-ads') "P1 metrics[].providerId is the id prefix"
Assert ($r.rows[0].metrics[$r.metrics[1].cellKey].current -eq 250) "P1 cellKey reads the SECOND metric's own value (the wrong-value path)"

# AC9: dimensions[] stays a plain string array; dimensionRefs carries the ids.
$r6 = Normalize-Widget @{id='w6b';visual='TABLE';section='s1'} $dc $null 0
Assert (@($r6.dimensions).Count -eq 2 -and ($r6.dimensions[0] -is [string]) -and ($r6.dimensions[1] -is [string])) "P1 AC9 dimensions[] is still a string array"
Assert ($r6.dimensions[0] -eq 'Campaign' -and $r6.dimensions[1] -eq 'Campaign') "P1 AC9 dimensions[] values byte-identical"
Assert ($r6.dimensionRefs[0].id -eq 'g:campaign' -and $r6.dimensionRefs[1].id -eq 'f:campaign') "P1 AC9 dimensionRefs carries both ids"

# AC3: rowKey is exact, ordinal-first, pipe-escaped, and '0' for a zero-dimension widget.
Assert ((Get-RowKey 2 @('Alpha','Brand | Search')) -eq '2|Alpha|Brand / Search') "P1 AC3 rowKey exact incl. literal-pipe escape"
Assert ((Get-RowKey 0 @()) -eq '0') "P1 AC3 zero-dimension rowKey is '0', not '0|'"
Assert ((Get-RowKey 5 @($null)) -eq '5|') "P1 AC3 null dim value does not throw"
Assert ($r6.rows[0].rowKey -eq '0|Alpha|Beta') "P1 AC3 rowKey emitted on the row"

# AC4: Build-WidgetInputs pairs each widget with ITS OWN outcome, by id, never positionally.
$wA=@{id='wa';visual='TABLE';section='s1'}; $wB=@{id='wb';visual='TABLE';section='s1'}; $wC=@{id='wc';visual='TABLE';section='s1'}
$ocs=@([ordered]@{id='wb';outcome='incomplete';reason='partial-pages';pagesFetched=3;endCursor='cur';truncated=$true;hasNextPage=$true},
       [ordered]@{id='wa';outcome='filled';reason=$null;pagesFetched=1;endCursor=$null;truncated=$false;hasNextPage=$false})
$inp = Build-WidgetInputs @($wA,$wB,$wC) @{} $ocs
Assert (@($inp).Count -eq 3) "P1 AC4 one input per pulled widget"
Assert ($inp[0].wmeta.id -eq 'wa' -and $inp[0].outcome.outcome -eq 'filled') "P1 AC4 pairing is by id, not by position"
Assert ($inp[1].wmeta.id -eq 'wb' -and $inp[1].outcome.reason -eq 'partial-pages') "P1 AC4 the out-of-order record still lands on its own widget"
Assert ($null -eq $inp[2].outcome) "P1 AC4 a widget with no record gets null, never a guess"
Assert ($inp[0].index -eq 0 -and $inp[2].index -eq 2) "P1 AC4/AC10 documentIndex is the ordinal in the pulled set"

# AC4 continued + AC5: completeness rides fetch INTENT, so kind='unknown' still reports.
$okOut=[ordered]@{id='w7';outcome='filled';reason=$null;pagesFetched=1;endCursor=$null;truncated=$false;hasNextPage=$false}
$badOut=[ordered]@{id='w8';outcome='incomplete';reason='partial-pages';pagesFetched=2;endCursor='c9';truncated=$true;hasNextPage=$true}
$rok = Normalize-Widget @{id='w7';visual='TABLE';section='s1'} $bl $okOut 0
$rbad = Normalize-Widget @{id='w8';visual='TABLE';section='s1'} (W $null) $badOut 1
Assert ($rok.pagesComplete -eq $true -and $rok.pageInfo.truncated -eq $false) "P1 AC4 clean fetch => pagesComplete true"
Assert ($rbad.pagesComplete -eq $false -and $rbad.pageInfo.endCursor -eq 'c9') "P1 AC4 partial-pages => pagesComplete false + endCursor"
Assert ($rbad.kind -eq 'unknown' -and $rbad.fetchOutcome -eq 'incomplete') "P1 AC5 a failed data widget degrades to kind=unknown but STILL reports completeness"
$emptyOut=[ordered]@{id='w9';outcome='empty-resolved';reason=$null;pagesFetched=1;endCursor=$null;truncated=$false;hasNextPage=$false}
$rem = Normalize-Widget @{id='w9';visual='TABLE';section='s1'} $bl $emptyOut 0
Assert ($rem.pagesComplete -eq $true) "P1 empty-resolved is an honest zero-row answer, not an incomplete one"
$rtxt = Normalize-Widget @{id='w10';visual='TEXT';section='s1'} (W ([pscustomobject]@{visual=@{id='TEXT'};displayOptions=[pscustomobject]@{title=$null};source=$null;manualKpiOptions=$null;content=$null;target=$null})) $okOut 0
Assert (-not $rtxt.Contains('pagesComplete')) "P1 a TEXT widget carries no completeness block"

# AC6: sectionHidden must not throw when the parallel map is unseeded.
Assert ($rok.sectionHidden -eq $false) "P1 AC6 unseeded secHidden => false, no throw"
$script:secHidden = @{ s1 = $true }
$rh = Normalize-Widget @{id='w11';visual='TABLE';section='s1'} $bl $okOut 0
Assert ($rh.sectionHidden -eq $true) "P1 AC6 hidden section => sectionHidden true"
$script:secHidden = @{}

# AC7/AC8: row-kind counts and the encounter-order currency set.
$nT = Node @(5) $null @{t=$true;s=$false}; $nS = Node @(3) $null @{t=$false;s=$true}; $nD = Node @(2) $null $null
$nD.node.meta = [pscustomobject]@{ currencyCode='USD' }; $nT.node.meta = [pscustomobject]@{ currencyCode='EUR' }
$mixed = W ([pscustomobject]@{ visual=@{id='TABLE'}; displayOptions=[pscustomobject]@{title=$null}; source=$src; manualKpiOptions=$null; comparisonFormat='ABSOLUTE'; content=$null; target=$null; dims=$null; metrics=(FieldsConn @([pscustomobject]@{name='Clicks';id='google-adwords:clicks'})); data=[pscustomobject]@{edges=@($nD,$nS,$nT)} })
$rm2 = Normalize-Widget @{id='w12';visual='TABLE';section='s1'} $mixed $okOut 0
Assert ($rm2.hasTotalRow -eq $true) "P1 AC7 hasTotalRow true when a total row is present"
Assert ($rm2.rowKindCounts.data -eq 1 -and $rm2.rowKindCounts.subtotal -eq 1 -and $rm2.rowKindCounts.total -eq 1) "P1 AC7 rowKindCounts sums to the row count"
Assert ($rm2.currencyCode -eq 'USD') "P1 AC8 currencyCode keeps its first-wins value"
Assert ($rm2.currencyCodes[0] -eq 'USD' -and $rm2.currencyCodes[1] -eq 'EUR') "P1 AC8 currencyCodes is encounter order, not sorted"
Assert ($rm2.currencyBasis -eq 'row-meta') "P1 AC8 currencyBasis row-meta when a row carried a code"

# AC12: both schemaVersion writers say 3, and there are exactly two of them.
$srcP1 = Get-Content (Join-Path $PSScriptRoot '..\skill\scripts\Get-SwydoReport.ps1') -Raw
$svWrites = @([regex]::Matches($srcP1,'schemaVersion=\d+'))
Assert ($svWrites.Count -eq 2) "P1 AC12 exactly two schemaVersion writers (got $($svWrites.Count))"
Assert (@($svWrites | Where-Object { $_.Value -eq 'schemaVersion=3' }).Count -eq 2) "P1 AC12 both writers emit schemaVersion=3"

# AC13: the field probe classifies on positive evidence, three-state, and bounds its detail.
$vAbsent = Get-FieldProbeVerdict 400 '{"errors":[{"message":"errors:Cannot query field \"serverRowTotal\" on type \"Widget\".","extensions":{"code":"GRAPHQL_VALIDATION_FAILED"}}]}' 'serverRowTotal'
Assert ($vAbsent.present -eq $false) "P1 AC13 validation error naming the field => present false"
$vPresent = Get-FieldProbeVerdict 200 '{"data":{"widget":{"dateRange":{"primary":{"type":"PARENT"}}}}}' 'dateRange'
Assert ($vPresent.present -eq $true) "P1 AC13 200 with data and no errors => present true"
$v401 = Get-FieldProbeVerdict 401 '' 'filters'
Assert ($v401.present -eq 'unknown') "P1 AC13 a 401 is NOT evidence the field exists"
$vOther = Get-FieldProbeVerdict 400 '{"errors":[{"message":"errors:Cannot query field \"somethingElse\" on type \"Widget\".","extensions":{"code":"GRAPHQL_VALIDATION_FAILED"}}]}' 'filters'
Assert ($vOther.present -eq 'unknown') "P1 AC13 a validation error naming ANOTHER field says nothing about this one"
$vLong = Get-FieldProbeVerdict 500 ('x' * 900) 'filters'
Assert ($vLong.detail.Length -le 300) "P1 AC13 probe detail is bounded to 300 chars"
Assert ((Limit-ProbeDetail 'see https://swy.do/shares/AbC123_x-9 now') -notmatch 'AbC123_x-9') "P1 AC13 probe detail scrubs a share link"
$cands = @(Get-FieldProbeCandidates)
Assert ($cands.Count -eq 7) "P1 AC13 seven GraphQL probe candidates"
foreach($need in @('widget.serverRowTotal','widget.dateRange','widget.filters','widget.segments','metrics[].aggregation','dims[].isPartition')){
  Assert (@($cands | Where-Object { $_.field -eq $need }).Count -eq 1) "P1 AC13 probe covers the parent (c3) candidate $need"
}
# Blob-keys probe: node is a GraphQL leaf, so a row-level field is answered from the deserialized blob.
$bkNode = [pscustomobject]@{ node = [pscustomobject]@{ cells=@(1); isTotals=$true; meta=$null } }
$bk = Get-BlobKeyProbe ([pscustomobject]@{ data=[pscustomobject]@{ widget=[pscustomobject]@{ data=[pscustomobject]@{ edges=@($bkNode) } } } })
Assert ($bk.present -eq $false -and ($bk.observedKeys -contains 'isTotals')) "P1 AC13 blob-keys probe reports the observed node key set"

Write-Host "== ANLZ-aUniformLattice-7: an unfiltered report must not claim it was filtered =="
$pfEmpty = Parse-PlatformFilter $null
Assert ($null -ne $pfEmpty) "ANLZ-7 Parse-PlatformFilter never collapses to null (the unary-comma return)"
Assert (@($pfEmpty).Count -eq 0) "ANLZ-7 no filter => an EMPTY array, not null"
$jsonRt = ([ordered]@{ providerFilter=$pfEmpty } | ConvertTo-Json -Depth 100 -Compress)
Assert ($jsonRt -eq '{"providerFilter":[]}') "ANLZ-7 an empty filter serializes as [] and never as {} (got $jsonRt)"
$pfReal = Parse-PlatformFilter 'Google-Adwords, facebook-ads'
Assert ($pfReal.Count -eq 2) "ANLZ-7 a real filter still parses and lowercases"
Assert (($pfReal -join ',') -eq 'facebook-ads,google-adwords') "ANLZ-7 a real filter is still lowercased and sorted-unique"

Write-Host "== trend: Test-TrendTimeWidget =="
Assert (Test-TrendTimeWidget @('Month')) "Month => time"
Assert (Test-TrendTimeWidget @('Date')) "Date => time"
Assert (Test-TrendTimeWidget @('Week')) "Week => time"
Assert (-not (Test-TrendTimeWidget @('Campaign'))) "Campaign => not time"
Assert (-not (Test-TrendTimeWidget @('Keyword'))) "Keyword => not time"
Assert (-not (Test-TrendTimeWidget @('Update'))) "Update (contains 'date') => not time"

Write-Host "== trend: ConvertTo-MonthKey =="
Assert ((ConvertTo-MonthKey '2025-04') -eq '2025-04') "YYYY-MM passthrough"
Assert ((ConvertTo-MonthKey '2025-04-15') -eq '2025-04') "YYYY-MM-DD => YYYY-MM"
Assert ((ConvertTo-MonthKey '202504') -eq '2025-04') "YYYYMM => YYYY-MM"
Assert ($null -eq (ConvertTo-MonthKey 'Total')) "non-month => null"
Assert ($null -eq (ConvertTo-MonthKey $null)) "null => null"

Write-Host "== trend: month ordinal arithmetic =="
Assert ((OrdinalToMonthKey (MonthKeyToOrdinal '2025-04')) -eq '2025-04') "ordinal roundtrip"
Assert (((MonthKeyToOrdinal '2025-04') - (MonthKeyToOrdinal '2025-03')) -eq 1) "adjacent within year => 1"
Assert (((MonthKeyToOrdinal '2025-01') - (MonthKeyToOrdinal '2024-12')) -eq 1) "year boundary => 1"
Assert ($null -eq (MonthKeyToOrdinal 'x')) "bad => null"

Write-Host "== trend: Test-TrailingContiguous =="
Assert (Test-TrailingContiguous @('2025-01','2025-02','2025-03') 2) "consecutive => true"
Assert (Test-TrailingContiguous @('2024-12','2025-01') 2) "year-boundary consecutive => true"
Assert (-not (Test-TrailingContiguous @('2025-01','2025-03') 2)) "gap in trailing 2 => false"
Assert (-not (Test-TrailingContiguous @('2025-05') 2)) "single => false"
Assert (Test-TrailingContiguous @('2025-01','2025-05','2025-06') 2) "trailing 2 consecutive (older gap ok) => true"

Write-Host "== trend: Select-CeilingBracket =="
$b1=Select-CeilingBracket @{48=0;36=0;24=25;18=18;12=12}; Assert ($b1.R -eq 24 -and $b1.F -eq 36) "30mo-ish => bracket [24,36]"
$b2=Select-CeilingBracket @{48=40;36=36;24=24;18=18;12=12}; Assert ($b2.R -eq 48 -and $null -eq $b2.F) "widest has rows => R=48, no F"
$b3=Select-CeilingBracket @{48=0;36=0;24=0;18=0;12=0};      Assert ($null -eq $b3.R -and $b3.F -eq 12) "all empty => R null"
$b4=Select-CeilingBracket @{48=0;36=0;24=0;18=20;12=12};    Assert ($b4.R -eq 18 -and $b4.F -eq 24) "FB-like overshoot => bracket [18,24]"

Write-Host "== trend: Get-NextBisectN =="
Assert ((Get-NextBisectN 24 36) -eq 30) "mid(24,36)=30"
Assert ((Get-NextBisectN 18 24) -eq 21) "mid(18,24)=21"
Assert ($null -eq (Get-NextBisectN 24 25)) "converged (F-R<=1) => null"
Assert ($null -eq (Get-NextBisectN 18 $null)) "no F => null"

Write-Host "== trend: Test-CeilingFresh / Get-CurrentMonthKey =="
$nowT=[datetimeoffset]'2026-07-06T00:00:00Z'
Assert (Test-CeilingFresh (([datetimeoffset]'2026-07-01T00:00:00Z').ToString('o')) $nowT 30) "5 days => fresh"
Assert (-not (Test-CeilingFresh (([datetimeoffset]'2026-05-01T00:00:00Z').ToString('o')) $nowT 30)) "66 days => stale"
Assert (-not (Test-CeilingFresh $null $nowT 30)) "null discoveredAt => not fresh"
Assert ((Get-CurrentMonthKey ([datetimeoffset]'2026-07-06T12:00:00Z')) -eq '2026-07') "current month key"

Write-Host "== trend: Get-TrendMonthCells =="
function TNode($cells,$isT,$isS,$cc){ [pscustomobject]@{ node=[pscustomobject]@{ cells=$cells; compareCells=$null; meta=[pscustomobject]@{currencyCode=$cc}; isTotals=$isT; isSubtotals=$isS } } }
$twobj = W ([pscustomobject]@{
  metrics=(FieldsConn @([pscustomobject]@{name='Cost';id='google-adwords:cost_micros'}, [pscustomobject]@{name='Clicks';id='google-adwords:clicks'}))
  dims=(FieldsConn @([pscustomobject]@{name='Month';id='d:month'}))
  data=[pscustomobject]@{ edges=@(
    (TNode @($null,999,999) $true $false 'USD')          # total => excluded
    (TNode @($null,999,999) $false $true 'USD')          # subtotal => excluded
    (TNode @('2025-04',1000000,50) $false $false 'USD')
    (TNode @('2025-05',2000000,60) $false $false 'USD')
    (TNode @('Total',1,1) $false $false 'USD')           # non-month label => excluded
  ) }
})
$mc = Get-TrendMonthCells $twobj
Assert ($mc.windowStatus -eq 'ok') "windowStatus ok"
Assert (@($mc.months).Count -eq 2) "2 real month rows (totals/subtotals/non-month excluded), got $(@($mc.months).Count)"
Assert ($mc.months[0].month -eq '2025-04') "first month 2025-04"
Assert ($mc.months[0].values['google-adwords:cost_micros'] -eq 1000000) "cost cell mapped by metric id"
Assert ($mc.months[0].values['google-adwords:clicks'] -eq 50) "clicks cell mapped by metric id"
Assert ($mc.months[0].currency -eq 'USD') "currency from node meta"
$mce = Get-TrendMonthCells (W ([pscustomobject]@{ metrics=(FieldsConn @()); dims=(FieldsConn @([pscustomobject]@{name='Month';id='d:month'})); data=[pscustomobject]@{edges=@()} }))
Assert ($mce.windowStatus -eq 'overshoot-empty') "empty window => overshoot-empty"
# currency resolved WIDGET-WIDE: a month row missing meta.currencyCode still gets the widget currency (M1)
$twmix = W ([pscustomobject]@{
  metrics=(FieldsConn @([pscustomobject]@{name='Cost';id='google-adwords:cost_micros'}))
  dims=(FieldsConn @([pscustomobject]@{name='Month';id='d:month'}))
  data=[pscustomobject]@{ edges=@(
    (TNode @('2025-04',1000000) $false $false 'USD')
    (TNode @('2025-05',0)       $false $false $null)   # low-activity month omits currency
  ) }
})
$mcm = Get-TrendMonthCells $twmix
Assert ($mcm.months[0].currency -eq 'USD' -and $mcm.months[1].currency -eq 'USD') "widget-wide currency: both months USD (not forked by a null-currency row)"
$mcx = Get-TrendMonthCells (W $null)
Assert ($mcx.windowStatus -eq 'error') "null widget => error"

Write-Host "== provider filter (--platform) =="
Assert (((Parse-PlatformFilter @('google-adwords','Facebook-Ads')) -join ',') -eq 'facebook-ads,google-adwords') "parse: lowercased + sorted-unique"
Assert (((Parse-PlatformFilter 'google-adwords, facebook-ads') -join ',') -eq 'facebook-ads,google-adwords') "parse: comma-list split + trim"
Assert ((Parse-PlatformFilter @()).Count -eq 0) "parse: empty => none"
Assert (Test-ProviderMatch @('google-adwords') @('google-adwords')) "match: hit"
Assert (-not (Test-ProviderMatch @('facebook-ads') @('google-adwords'))) "match: miss"
Assert (Test-ProviderMatch @('google-adwords','facebook-ads') @('facebook-ads')) "match: blended widget kept if ANY provider wanted (whole widget)"
Assert (Test-ProviderMatch @('anything') @()) "match: no filter => keep all"

Write-Host "== U8: Resolve-ReportPeriod =="
# build a wire-shaped dateRange fixture: { primary: { count, measure, type } }
function DR($count,$measure,$type){ [pscustomobject]@{ primary=[pscustomobject]@{ count=$count; measure=$measure; type=$type }; comparison=$null; baseDate=$null; timeZone=$null } }
function AT($y,$m,$d){ New-Object DateTime($y,$m,$d) }

# U8-E1: the live-verified pair (quarter/-1 @ 2026-07-06) => 2026-04..2026-06, wrapper fields
$r1 = Resolve-ReportPeriod (DR -1 'quarter' 'RELATIVE') (AT 2026 7 6)
# MODIFIED by EXTR-aUniformLattice-1 D4: the resolver's accepted domain changed (STATIC now resolves,
# month/-1 admitted after a live probe), so the marker must move. Leaving it at 1 would be exactly the
# silent-algorithm-change-under-an-unchanged-version U6 D10 forbids.
Assert ($r1.resolverVersion -eq 2) "E1 resolverVersion 2 (domain widened: STATIC + month/-1)"
Assert ($r1.rule -eq 'relative-last-complete') "E1 rule"
Assert ($r1.anchorDate -eq '2026-07-06') "E1 anchorDate"
Assert (-not $r1.Contains('note')) "E1 no note when resolved"
Assert ($r1.primary.startDate -eq '2026-04-01') "E1 startDate 2026-04-01"
Assert ($r1.primary.endDate -eq '2026-06-30') "E1 endDate 2026-06-30"
Assert ($r1.primary.startYm -eq '2026-04') "E1 startYm 2026-04"
Assert ($r1.primary.endYm -eq '2026-06') "E1 endYm 2026-06"
Assert ($r1.primary.calendarAligned -eq $true) "E1 calendarAligned true"
Assert ($r1.primary.measure -eq 'quarter' -and $r1.primary.count -eq -1) "E1 measure/count echo"

# U8-E2: cross-year quarter (mirrors TA label pin @ 2026-02-15 => Q4 2025)
$r2 = Resolve-ReportPeriod (DR -1 'quarter' 'RELATIVE') (AT 2026 2 15)
Assert ($r2.primary.startYm -eq '2025-10' -and $r2.primary.endYm -eq '2025-12') "E2 2025-10..2025-12"

# U8-E3: boundary day (July 1 belongs to the new quarter; Q2 is last complete)
$r3 = Resolve-ReportPeriod (DR -1 'quarter' 'RELATIVE') (AT 2026 7 1)
Assert ($r3.primary.startYm -eq '2026-04' -and $r3.primary.endYm -eq '2026-06') "E3 boundary day still Q2"

# MODIFIED by EXTR-aUniformLattice-1 D4. U8 left month/-1 unresolved pending "a credentialed live
# probe"; that probe has now run against the QCU report -- RELATIVE {count:-1,measure:month} and
# STATIC 2026-07-01..2026-07-31 returned identical values (Clicks current 2591, compare 5277), so
# Swydo's month/-1 IS the last COMPLETE month and our arithmetic matches it.
$r4 = Resolve-ReportPeriod (DR -1 'month' 'RELATIVE') (AT 2026 7 6)
Assert ($null -ne $r4.primary) "E4 month/-1 now RESOLVES (live-probe verified)"
Assert ($r4.primary.startDate -eq '2026-06-01' -and $r4.primary.endDate -eq '2026-06-30') "E4 month/-1 @ 2026-07-06 => last complete month 2026-06"
Assert ($r4.primary.calendarAligned -eq $true) "E4 month/-1 is calendar aligned"
# an UNVERIFIED measure still falls to the unresolved path, so the domain is a whitelist not a guess
$r4u = Resolve-ReportPeriod (DR -1 'week' 'RELATIVE') (AT 2026 7 6)
Assert ($null -eq $r4u.primary) "E4 week/-1 still unresolved (verified domain only)"
Assert ($r4u.Contains('note') -and $r4u.note -match 'measure') "E4 unverified-measure note names measure"

# U8-E5: year/-1 UNRESOLVED under the unattended domain
$r5 = Resolve-ReportPeriod (DR -1 'year' 'RELATIVE') (AT 2026 7 6)
Assert ($null -eq $r5.primary) "E5 year/-1 -> null (unattended domain: quarter-only)"
Assert ($r5.Contains('note') -and $r5.note -match 'measure') "E5 year note names measure"

# U8-E8 (FP): week/-1 -> null, note names measure, no throw
$r8 = Resolve-ReportPeriod (DR -1 'week' 'RELATIVE') (AT 2026 7 6)
Assert ($null -eq $r8.primary -and $r8.note -match 'measure') "E8 week/-1 -> null with measure note"

# U8-E9 (FP): day/-30 -> null (count out of domain first)
$r9 = Resolve-ReportPeriod (DR -30 'day' 'RELATIVE') (AT 2026 7 6)
Assert ($null -eq $r9.primary) "E9 day/-30 -> null"

# U8-E10 (FP): multi-count relative -> all null with a count note (EC-7)
foreach($cc in @(-3,-2,0,1)){
  $rc = Resolve-ReportPeriod (DR $cc 'quarter' 'RELATIVE') (AT 2026 7 6)
  Assert ($null -eq $rc.primary -and $rc.note -match 'count') "E10 quarter/$cc -> null with count note"
}
$rm3 = Resolve-ReportPeriod (DR -3 'month' 'RELATIVE') (AT 2026 7 6)
Assert ($null -eq $rm3.primary -and $rm3.note -match 'count') "E10 month/-3 -> null (count note)"

# U8-E11 (FP): non-RELATIVE type, null type, null dateRange, missing primary -> null, no throw
$r11a = Resolve-ReportPeriod (DR -1 'quarter' 'PERIOD') (AT 2026 7 6)
Assert ($null -eq $r11a.primary -and $r11a.note -match 'type') "E11 type PERIOD -> null with type note"
$r11b = Resolve-ReportPeriod (DR -1 'quarter' $null) (AT 2026 7 6)
Assert ($null -eq $r11b.primary -and $r11b.note -match 'type') "E11 type null -> null with type note"
$r11c = Resolve-ReportPeriod $null (AT 2026 7 6)
Assert ($null -eq $r11c.primary -and $r11c.note -match 'primary') "E11 null dateRange -> null, no throw"
$r11d = Resolve-ReportPeriod ([pscustomobject]@{ primary=$null }) (AT 2026 7 6)
Assert ($null -eq $r11d.primary -and $r11d.note -match 'primary') "E11 missing primary -> null, no throw"

# U8-E12: count typing tolerance + fractional banker's-rounding guard (the [double] cast must-fix)
$r12a = Resolve-ReportPeriod (DR ([long]-1) 'quarter' 'RELATIVE') (AT 2026 7 6)
Assert ($r12a.primary.startYm -eq '2026-04') "E12 [long]-1 resolves"
$r12b = Resolve-ReportPeriod (DR ([double]-1.0) 'quarter' 'RELATIVE') (AT 2026 7 6)
Assert ($r12b.primary.startYm -eq '2026-04') "E12 [double]-1.0 resolves"
$r12c = Resolve-ReportPeriod (DR '-1' 'quarter' 'RELATIVE') (AT 2026 7 6)
Assert ($r12c.primary.startYm -eq '2026-04') "E12 string '-1' resolves"
$r12d = Resolve-ReportPeriod (DR 'abc' 'quarter' 'RELATIVE') (AT 2026 7 6)
Assert ($null -eq $r12d.primary) "E12 'abc' count -> null (no crash)"
# the [double]-not-[int] must-fix: fractional counts must NOT resolve (banker's rounding to -1)
$r12e = Resolve-ReportPeriod (DR -1.4 'quarter' 'RELATIVE') (AT 2026 7 6)
Assert ($null -eq $r12e.primary) "E12 count -1.4 -> null (would be -1 under [int] banker's round)"
$r12f = Resolve-ReportPeriod (DR -0.6 'quarter' 'RELATIVE') (AT 2026 7 6)
Assert ($null -eq $r12f.primary) "E12 count -0.6 -> null (would be -1 under [int] banker's round)"

# U8-E13: every resolved output is invariant-culture shaped + calendarAligned recomputable from dates
$r13 = Resolve-ReportPeriod (DR -1 'quarter' 'RELATIVE') (AT 2026 7 6)
$sd=[datetime]::ParseExact($r13.primary.startDate,'yyyy-MM-dd',$null); $ed=[datetime]::ParseExact($r13.primary.endDate,'yyyy-MM-dd',$null)
Assert ((($sd.Day -eq 1) -and ($ed.AddDays(1).Day -eq 1)) -eq $r13.primary.calendarAligned) "E13 calendarAligned recomputable"
Assert ($r13.primary.startYm -match '^[0-9]{4}-(0[1-9]|1[0-2])$') "E13 startYm shape"
Assert ($r13.primary.endYm -match '^[0-9]{4}-(0[1-9]|1[0-2])$') "E13 endYm shape"
Assert ($r13.anchorDate -match '^[0-9]{4}-[0-9]{2}-[0-9]{2}$') "E13 anchorDate shape"

# U8-E14: wrapper key contract
$k1 = @($r1.Keys)
Assert (($k1 -join ',') -eq 'resolverVersion,rule,anchorDate,primary') "E14 resolved wrapper keys exactly 4"
$k4 = @($r4u.Keys)
Assert (($k4 -join ',') -eq 'resolverVersion,rule,anchorDate,primary,note') "E14 unresolved wrapper adds note"

# ============================================================================================
# EXTR-aPatientHarvest-1 - completeness under a slow Swydo backend.
# Offline throughout: a fake ClientWebSocket plus test-scope overrides of Invoke-GQL / Connect-Ws /
# Start-Sleep. No network, no sleeping.
# ============================================================================================
Write-Host "== aPatientHarvest: fake websocket harness =="

# A stand-in for ClientWebSocket. ReceiveAsync hands back a real Task<WebSocketReceiveResult> so the
# production Ws-Recv exercises its genuine Wait/Result/pending logic rather than a mock of it.
function New-FakeWs {
  $ws = [pscustomobject]@{ State='Open'; Q=(New-Object System.Collections.Queue); Sent=(New-Object System.Collections.ArrayList)
                           Disposed=$false; NextFaults=$false; LastTcs=$null; PendingSeg=$null; Receives=0 }
  Add-Member -InputObject $ws -MemberType ScriptMethod -Name ReceiveAsync -Value {
    param($seg,$ct)
    $this.Receives = $this.Receives + 1
    $this.PendingSeg = $seg
    $tcs = New-Object 'System.Threading.Tasks.TaskCompletionSource[System.Net.WebSockets.WebSocketReceiveResult]'
    $this.LastTcs = $tcs
    if($this.NextFaults){ $this.NextFaults=$false; $tcs.SetException((New-Object System.Exception('socket died'))); return $tcs.Task }
    if($this.Q.Count -gt 0){
      $b=[Text.Encoding]::UTF8.GetBytes([string]$this.Q.Dequeue())
      [Array]::Copy($b,0,$seg.Array,$seg.Offset,$b.Length)
      $tcs.SetResult((New-Object System.Net.WebSockets.WebSocketReceiveResult($b.Length,'Text',$true)))
    }
    return $tcs.Task
  }
  Add-Member -InputObject $ws -MemberType ScriptMethod -Name SendAsync -Value {
    param($seg,$type,$eom,$ct)
    [void]$this.Sent.Add([Text.Encoding]::UTF8.GetString($seg.Array,$seg.Offset,$seg.Count))
    $t = New-Object 'System.Threading.Tasks.TaskCompletionSource[bool]'; $t.SetResult($true); return $t.Task
  }
  Add-Member -InputObject $ws -MemberType ScriptMethod -Name Dispose -Value { $this.Disposed=$true }
  # Deliver a frame the way a real socket does: if a receive is already outstanding, COMPLETE it;
  # otherwise buffer for the next one. Without this the fake would only ever hand over frames that
  # were queued before ReceiveAsync was called, which is not how a push channel behaves.
  Add-Member -InputObject $ws -MemberType ScriptMethod -Name Push -Value {
    param($msg)
    if($this.LastTcs -and (-not $this.LastTcs.Task.IsCompleted) -and $this.PendingSeg){
      $b=[Text.Encoding]::UTF8.GetBytes([string]$msg)
      [Array]::Copy($b,0,$this.PendingSeg.Array,$this.PendingSeg.Offset,$b.Length)
      $this.LastTcs.SetResult((New-Object System.Net.WebSockets.WebSocketReceiveResult($b.Length,'Text',$true)))
    } else {
      [void]$this.Q.Enqueue([string]$msg)
    }
  }
  return $ws
}
# Complete a receive that was left pending, writing into the very buffer segment production handed us.
function Complete-FakeRecv($ws,$msg){
  $b=[Text.Encoding]::UTF8.GetBytes([string]$msg)
  [Array]::Copy($b,0,$ws.PendingSeg.Array,$ws.PendingSeg.Offset,$b.Length)
  $ws.LastTcs.SetResult((New-Object System.Net.WebSockets.WebSocketReceiveResult($b.Length,'Text',$true)))
}
$VERDICT_OK  = '{"kind":3,"payload":{"id":"dataRows:view:abc-1","status":"RESOLVED"}}'
$VERDICT_NO  = '{"kind":3,"payload":{"id":"dataRows:view:abc-2","status":"REJECTED"}}'
$KEEPALIVE   = '{"kind":4,"payload":{}}'
function RowsJson($n){
  $edges = @(); for($i=0;$i -lt $n;$i++){ $edges += '{"node":{"cells":[1]}}' }
  return ('{"data":{"widget":{"id":"w","content":null,"data":{"edges":[' + ($edges -join ',') + '],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}')
}
$EMPTY_JSON = '{"data":{"widget":{"id":"w","content":null,"data":{"edges":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}'

# Neutralise the two things that would reach outside the process.
function Start-Sleep { param([int]$Seconds,[int]$Milliseconds) }
function Connect-Ws {
  $script:connectCalls = $script:connectCalls + 1
  $script:pendingRecv = $null
  if($script:connectShouldWork){ $script:socketId='sock-reconnected'; return $true }
  $script:socketId=$null; return $false
}
function Setup-Fetch($plan){
  Reset-FetchState
  if($null -eq $plan){ $plan = Get-FetchPlan 2 }
  $script:fetchPlan=$plan; $script:runWaitCapSec=60; $script:socketId='sock1'
  $script:dr=$null; $script:cp=$null
  $script:connectCalls=0; $script:connectShouldWork=$true
  $script:gqlCalls=0; $script:gqlVars=(New-Object System.Collections.ArrayList)
  $script:lastFetchOutcome=$null
  return @{ plan=$plan; maxWaitSec=$plan.maxWaitSec }
}
$W = @{ id='w'; visual='TABLE' }
$srcPath = Join-Path $PSScriptRoot '..\skill\scripts\Get-SwydoReport.ps1'

Write-Host "== AC1: a timed-out slice must not lose the frame that arrives next =="
Reset-FetchState
$fw = New-FakeWs; $script:ws=$fw
Assert ($null -eq (Ws-Recv 20)) "AC1 empty socket => null"
Assert ($null -ne $script:pendingRecv) "AC1 pending receive is HELD after a timed-out slice"
Complete-FakeRecv $fw $VERDICT_OK
$got = Ws-Recv 200
Assert ($got -eq $VERDICT_OK) "AC1 the late frame is delivered to the NEXT call (shipped code lost it)"
Assert ($null -eq $script:pendingRecv) "AC1 slot cleared once Result was read"
Assert ($fw.Receives -eq 1) "AC1 exactly ONE ReceiveAsync across both calls (no illegal concurrent receive)"

Write-Host "== AC14/AC15: a faulted receive must not deafen the run =="
Reset-FetchState
$fw2 = New-FakeWs; $script:ws=$fw2; $fw2.NextFaults=$true
$null = Ws-Recv 50
Assert ($null -eq $script:pendingRecv) "AC14 a faulted task is cleared, never re-awaited forever"
$fw3 = New-FakeWs; $script:ws=$fw3; [void]$fw3.Q.Enqueue($VERDICT_OK)
Assert ((Ws-Recv 200) -eq $VERDICT_OK) "AC14 receiver is live again after the fault"
Reset-FetchState
$fw4 = New-FakeWs; $script:ws=$fw4
$null = Ws-Recv 20
Assert ($null -ne $script:pendingRecv) "AC15 pending exists before reconnect"
[void](Connect-Ws)
Assert ($null -eq $script:pendingRecv) "AC15 reconnect drops the pre-reconnect receive (no resurrection)"
$srcConn = Get-Content $srcPath -Raw
Assert ($srcConn -match 'function Connect-Ws \{[^\r\n]*\r?\n\s*\$script:pendingRecv = \$null') "AC15 Connect-Ws nulls the pending slot as its FIRST statement"

Write-Host "== Get-FetchPlan / Get-WidgetOutcome (pure) =="
$pl = Get-FetchPlan 90
Assert ($pl.maxWaitSec -eq 90) "plan echoes maxWaitSec"
Assert ($pl.drainSliceMs -gt 0) "drainSliceMs is NON-zero (Wait(0) would no-op the drain)"
Assert ((Get-FetchPlan 0).maxWaitSec -eq 1) "plan floors maxWaitSec at 1"
Assert ((Get-FetchPlan $null).maxWaitSec -eq 90) "plan defaults to 90"
Assert ((Get-WidgetOutcome 'RESOLVED' 3 5000 0) -eq 'filled') "rows => filled"
Assert ((Get-WidgetOutcome $null 3 5000 0) -eq 'filled') "rows without a verdict => filled"
Assert ((Get-WidgetOutcome 'RESOLVED' 0 5000 0) -eq 'empty-resolved') "resolved + no rows => genuinely empty"
Assert ((Get-WidgetOutcome 'resolved' 0 5000 0) -eq 'empty-resolved') "verdict compare is case-insensitive"
Assert ((Get-WidgetOutcome 'REJECTED' 0 5000 0) -eq 'rejected') "refused => rejected"
Assert ((Get-WidgetOutcome $null 0 0 0) -eq 'incomplete') "no verdict => incomplete"
Assert ((Get-WidgetOutcome 'RESOLVED' 0 5000 1) -eq 'incomplete') "AC16 core: resolved+empty is NOT trusted while a compute is outstanding"
Assert ((Get-WidgetOutcome 'WHATEVER' 0 5000 0) -eq 'incomplete') "an unmapped status blocks conservatively"

Write-Host "== AC7/AC8: Get-ExtractionCompleteness (pure) =="
$plan90 = Get-FetchPlan 90
$bs = @{ maxTotalWaitSec=420; totalWaitedMs=1234; budgetExhausted=$false }
$cAll = Get-ExtractionCompleteness @(
  @{ id='a'; visual='KPI'; outcome='filled'; reason=$null; waitedMs=0; lastVerdict=$null; queries=1; pagesFetched=1 }
  @{ id='b'; visual='TABLE'; outcome='empty-resolved'; reason=$null; waitedMs=1200; lastVerdict='RESOLVED'; queries=2; pagesFetched=0 }
) $plan90 $bs
Assert ($cAll.extractionComplete -eq $true) "AC8 filled + empty-resolved => complete"
Assert (@($cAll.incompleteWidgets).Count -eq 0) "AC8 incompleteWidgets is an @()-wrapped EMPTY array"
Assert ($cAll.fetchBudget.totalWaitedMs -eq 1234) "fetchBudget carries what the run actually spent"
Assert ($cAll.fetchBudget.maxWaitSec -eq 90) "fetchBudget echoes the per-widget budget"
$cInc = Get-ExtractionCompleteness @(
  @{ id='a'; visual='KPI'; outcome='filled'; reason=$null; waitedMs=0; lastVerdict=$null; queries=1; pagesFetched=1 }
  @{ id='z'; visual='TABLE'; outcome='incomplete'; reason='budget-exhausted'; waitedMs=90000; lastVerdict=$null; queries=31; pagesFetched=0 }
) $plan90 $bs
Assert ($cInc.extractionComplete -eq $false) "AC7 one unverdicted widget => incomplete"
Assert (@($cInc.incompleteWidgets).Count -eq 1) "AC7 exactly the offending widget is listed"
Assert ($cInc.incompleteWidgets[0].id -eq 'z') "AC7 names the widget"
Assert ($cInc.incompleteWidgets[0].reason -eq 'budget-exhausted') "AC7 carries the reason"
$cRej = Get-ExtractionCompleteness @(@{ id='r'; visual='TABLE'; outcome='rejected'; reason=$null; waitedMs=50; lastVerdict='REJECTED'; queries=1; pagesFetched=0 }) $plan90 $bs
Assert ($cRej.extractionComplete -eq $false) "owner fork 3: REJECTED on the report path blocks publish"
Assert ($cRej.incompleteWidgets[0].reason -eq 'rejected') "rejected carries its own reason"
$cNull = Get-ExtractionCompleteness @() $plan90 $bs
Assert ($cNull.extractionComplete -eq $true) "no widgets => complete"
Assert (@($cNull.incompleteWidgets).Count -eq 0) "empty outcome set => empty array"

Write-Host "== AC2/AC3/AC4/AC5: verdict-driven fetch =="
$opt = Setup-Fetch $null
$fwA = New-FakeWs; $script:ws=$fwA
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; [void]$script:gqlVars.Add($vars); return (RowsJson 3) }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:gqlCalls -eq 1) "AC5 warm widget costs exactly ONE query"
Assert ($script:lastFetchOutcome.outcome -eq 'filled') "AC5 warm widget => filled"
Assert ($script:lastFetchOutcome.waitedMs -eq 0) "AC5 warm widget waits zero ms"
Assert (@($o.data.widget.data.edges).Count -eq 3) "AC5 the object is returned unchanged"

$opt = Setup-Fetch $null
$fwB = New-FakeWs; $script:ws=$fwB
# The verdict arrives AFTER the query that kicks off the compute, so it must be enqueued there. A
# frame queued before the call would be eaten by the pre-fire drain - correctly, since such a frame
# could only belong to a previous widget. That is exactly the mis-attribution AC16 covers.
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; if($script:gqlCalls -eq 1){ $script:ws.Push($VERDICT_OK); return $EMPTY_JSON }; return (RowsJson 2) }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:lastFetchOutcome.outcome -eq 'filled') "AC2 RESOLVED then rows => filled"
Assert ($script:gqlCalls -eq 2) "AC2 re-queries as soon as the verdict lands (2 calls, not a poll cycle)"
Assert ($script:lastFetchOutcome.lastVerdict -eq 'RESOLVED') "AC2 verdict recorded"

$opt = Setup-Fetch $null
$fwC = New-FakeWs; $script:ws=$fwC
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; if($script:gqlCalls -eq 1){ $script:ws.Push($VERDICT_NO) }; return $EMPTY_JSON }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:lastFetchOutcome.outcome -eq 'rejected') "AC3 REJECTED => rejected"
Assert ($script:gqlCalls -eq 1) "AC3 no re-query after a refusal (rows are never coming)"

$opt = Setup-Fetch $null
$fwD = New-FakeWs; $script:ws=$fwD
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; if($script:gqlCalls -eq 1){ $script:ws.Push($KEEPALIVE); $script:ws.Push($VERDICT_OK); return $EMPTY_JSON }; return (RowsJson 1) }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:lastFetchOutcome.outcome -eq 'filled') "AC4 keepalive does not end the wait"
Assert (@($fwD.Sent | Where-Object { $_ -match '"kind":5' }).Count -ge 1) "AC4 a kind:4 keepalive is answered with kind:5"

$opt = Setup-Fetch $null
$fwE = New-FakeWs; $script:ws=$fwE
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; if($script:gqlCalls -eq 1){ $script:ws.Push($VERDICT_OK) }; return $EMPTY_JSON }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:lastFetchOutcome.outcome -eq 'empty-resolved') "AC8 resolved + still empty => genuinely empty, not a failure"
Assert ($script:lastFetchOutcome.lastVerdict -eq 'RESOLVED') "AC8 the verdict that justified 'empty' is recorded"

Write-Host "== AC7 live / AC16: budget exhaustion and the stale-verdict trap =="
$opt = Setup-Fetch (Get-FetchPlan 1)
$fwF = New-FakeWs; $script:ws=$fwF
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; return $EMPTY_JSON }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:lastFetchOutcome.outcome -eq 'incomplete') "AC7 silent socket => incomplete"
Assert ($script:lastFetchOutcome.reason -eq 'budget-exhausted') "AC7 reason is budget-exhausted"
Assert ($script:connectCalls -ge 1) "AC16 an unverdicted widget forces a reconnect, orphaning its compute"
Assert ($script:outstandingComputes -eq 0) "AC16 a SUCCESSFUL reconnect clears the outstanding counter"

$opt = Setup-Fetch (Get-FetchPlan 1)
$script:connectShouldWork = $false
$fwG = New-FakeWs; $script:ws=$fwG
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; return $EMPTY_JSON }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:outstandingComputes -ge 1) "AC16 a failed reconnect leaves the compute outstanding"
$script:socketId='sock1'; $script:gqlCalls=0     # count B's queries, not A's
$fwH = New-FakeWs; $script:ws=$fwH
# Widget A's compute finishes late and pushes ITS verdict while widget B is waiting. Reading that as
# B's answer is the silent-gap bug: B would be certified 'empty-resolved' and ship as zero activity.
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; if($script:gqlCalls -eq 1){ $script:ws.Push($VERDICT_OK) }; return $EMPTY_JSON }
$o = Fetch-Widget @{ id='wB'; visual='TABLE' } $null $null $opt
Assert ($script:lastFetchOutcome.outcome -eq 'incomplete') "AC16 a stale RESOLVED does NOT certify widget B as empty"
Assert ($script:lastFetchOutcome.reason -eq 'stale-verdict-risk') "AC16 the reason names the risk"

Write-Host "== AC6/AC17: transport faults never truncate silently =="
$opt = Setup-Fetch (Get-FetchPlan 1)
$fwI = New-FakeWs; $script:ws=$fwI; [void]$fwI.Q.Enqueue($VERDICT_OK)
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; if($script:gqlCalls -eq 1){ return (New-FetchFailure 'transport' 3 'timed out') }; return (RowsJson 2) }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:lastFetchOutcome.outcome -eq 'incomplete') "AC6 a transport fault ends the widget, it does not kill the run"
Assert ($script:lastFetchOutcome.reason -eq 'transport-failed') "AC6 reason is transport-failed"
Assert (Test-FetchFailed (New-FetchFailure 'transport' 3 'x')) "the failure marker is recognisable"
Assert (-not (Test-FetchFailed '{"data":{}}')) "a JSON string is NOT a failure marker"
Assert (-not (Test-FetchFailed $null)) "null is not a failure marker"

$opt = Setup-Fetch $null
$fwJ = New-FakeWs; $script:ws=$fwJ
$P1 = '{"data":{"widget":{"id":"w","content":null,"data":{"edges":[{"node":{"cells":[1]}}],"pageInfo":{"hasNextPage":true,"endCursor":"CUR1"}}}}}'
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; if($script:gqlCalls -eq 1){ return $P1 }; return (New-FetchFailure 'transport' 3 'page 2 died') }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:lastFetchOutcome.outcome -eq 'incomplete') "AC17 a faulted page is NOT a last page"
Assert ($script:lastFetchOutcome.reason -eq 'partial-pages') "AC17 reason is partial-pages"
Assert ($script:lastFetchOutcome.endCursor -eq 'CUR1') "AC17 records where the truncation happened"
$cPart = Get-ExtractionCompleteness @($script:lastFetchOutcome) (Get-FetchPlan 90) @{ maxTotalWaitSec=420; totalWaitedMs=0; budgetExhausted=$false }
Assert ($cPart.extractionComplete -eq $false) "AC17 a truncated widget makes the extraction incomplete"

Write-Host "== AC12/AC18: run budget and socket loss =="
$opt = Setup-Fetch (Get-FetchPlan 5)
$script:runWaitCapSec = 0
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; return $EMPTY_JSON }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:lastFetchOutcome.outcome -eq 'incomplete') "AC12 an exhausted run budget ends the widget"
Assert ($script:lastFetchOutcome.reason -eq 'run-budget-exhausted') "AC12 reason distinguishes run budget from widget budget"
Assert ($script:gqlCalls -eq 0) "AC12 no query is issued once the run budget is gone"

$opt = Setup-Fetch (Get-FetchPlan 5)
$script:connectShouldWork=$false; $script:socketId=$null
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; return $EMPTY_JSON }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:lastFetchOutcome.reason -eq 'socket-lost') "AC18 no socketId => socket-lost, not a full-budget wait"
Assert ($script:gqlCalls -eq 0) "AC18 never queries without a socketId"
Reset-FetchState
$script:fetchPlan=(Get-FetchPlan 5); $script:connectShouldWork=$false; $script:connectCalls=0
$r1=Reset-Socket; $r2=Reset-Socket; $r3=Reset-Socket; $r4=Reset-Socket
Assert ((-not $r1) -and (-not $r4)) "AC18 failed reconnects report failure"
Assert ($script:connectCalls -eq (Get-FetchPlan 5).maxReconnects) "AC18 reconnect attempts stop exactly at maxReconnects"

Write-Host "== AC19: the request the run body sends is byte-identical to pre-change =="
$opt = Setup-Fetch $null
$script:dr = [pscustomobject]@{ primary=[pscustomobject]@{ count=-1; measure='quarter'; type='RELATIVE' } }
$script:cp = 'PREVIOUS_PERIOD'
$fwK = New-FakeWs; $script:ws=$fwK
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; [void]$script:gqlVars.Add($vars); return (RowsJson 1) }
$null = Fetch-Widget $W $null $null $opt
$v = $script:gqlVars[0]
Assert ($v.sid -eq 'sock1') "AC19 socketId unchanged"
Assert ($v.cp -eq 'PREVIOUS_PERIOD') "AC19 compare period unchanged"
Assert ($v.dr.primary.measure -eq 'quarter') "AC19 a null dr still resolves to the report range"
Assert ($null -eq $v.after) "AC19 first page still asks after=null"

Write-Host "== AC23: the drain consumes a leftover verdict =="
Reset-FetchState
$script:fetchPlan=(Get-FetchPlan 2)
$fwL = New-FakeWs; $script:ws=$fwL; [void]$fwL.Q.Enqueue($VERDICT_OK); [void]$fwL.Q.Enqueue($KEEPALIVE)
$n = Drain-Ws $script:fetchPlan
Assert ($n -eq 2) "AC23 the drain consumes everything already buffered"
Assert ($null -eq (Ws-Recv 20)) "AC23 nothing is left to be mistaken for the next widget's verdict"

Write-Host "== AC11: ceiling evidence (pure) =="
Assert (Test-CeilingStillValid ([ordered]@{ state='has-months'; months=@('2025-01','2025-02') }) 2) "months present => admissible"
Assert (-not (Test-CeilingStillValid ([ordered]@{ state='rejected'; months=@() }) 2)) "a refusal is not evidence of history"
Assert (-not (Test-CeilingStillValid ([ordered]@{ state='unsettled'; months=@() }) 2)) "an unanswered window is NEVER read as a ceiling"
Assert (-not (Test-CeilingStillValid ([ordered]@{ state='empty-resolved'; months=@() }) 2)) "resolved-but-empty carries no months"
Assert (-not (Test-CeilingStillValid $null 2)) "null probe => not admissible"
Assert (-not (Test-CeilingStillValid ([ordered]@{ state='has-months'; months=@('2025-01','2025-03') }) 2)) "gapped months => not admissible"

Write-Host "== Get-TrendMonthCells: unsettled is not overshoot =="
$emptyW = W ([pscustomobject]@{ metrics=(FieldsConn @()); dims=(FieldsConn @([pscustomobject]@{name='Month';id='d:month'})); data=[pscustomobject]@{edges=@()} })
Assert ((Get-TrendMonthCells $emptyW).windowStatus -eq 'overshoot-empty') "empty with no outcome => overshoot-empty (unchanged)"
Assert ((Get-TrendMonthCells $emptyW @{ outcome='incomplete' }).windowStatus -eq 'unsettled') "empty from an INCOMPLETE fetch => unsettled, never overshoot"
Assert ((Get-TrendMonthCells (W $null) @{ outcome='incomplete' }).windowStatus -eq 'unsettled') "null widget from an incomplete fetch => unsettled"
Assert ((Get-TrendMonthCells (W $null)).windowStatus -eq 'error') "null widget with no outcome => error (unchanged)"

Write-Host "== Count-Edges: the @(`$null).Count trap (caught by live verification) =="
# @($null).Count is 1. Left unguarded, a null edge list reads as ONE row and an empty widget is
# classified 'filled' - the exact silent failure this unit exists to prevent.
Assert ((Count-Edges $null) -eq 0) "null object => 0 rows, not 1"
Assert ((Count-Edges (W $null)) -eq 0) "null widget => 0 rows, not 1"
Assert ((Count-Edges (W ([pscustomobject]@{ data=$null }))) -eq 0) "null data => 0 rows, not 1"
Assert ((Count-Edges (W ([pscustomobject]@{ data=[pscustomobject]@{ edges=$null } }))) -eq 0) "null edges => 0 rows, not 1"
Assert ((Count-Edges (W ([pscustomobject]@{ data=[pscustomobject]@{ edges=@() } }))) -eq 0) "empty edges => 0 rows"
Assert ((Count-Edges (($EMPTY_JSON | ConvertFrom-Json))) -eq 0) "a real empty response => 0 rows"
Assert ((Count-Edges (((RowsJson 3) | ConvertFrom-Json))) -eq 3) "a real 3-row response => 3 rows"
Assert ((Count-Edges (((RowsJson 1) | ConvertFrom-Json))) -eq 1) "a genuine single row is still 1 (not confused with the null case)"
# and end to end: a widget whose response has no edges must never come back 'filled'
$opt = Setup-Fetch (Get-FetchPlan 1)
$fwM = New-FakeWs; $script:ws=$fwM
function Invoke-GQL($q,$vars,[switch]$NoRetry){ $script:gqlCalls++; return '{"data":{"widget":{"id":"w","content":null,"data":null}}}' }
$o = Fetch-Widget $W $null $null $opt
Assert ($script:lastFetchOutcome.outcome -ne 'filled') "a null data block never classifies as filled"

Write-Host "== AC22: no unbounded network call may exist in the extractor =="
$srcG = Get-Content $srcPath -Raw
$callSites = @([regex]::Matches($srcG,'Invoke-(WebRequest|RestMethod)[^\r\n]*'))
Assert ($callSites.Count -ge 3) "AC22 the scan actually found the call sites (guard against a silent zero-match pass)"
$unbounded = @($callSites | Where-Object { $_.Value -notmatch '-TimeoutSec' })
Assert ($unbounded.Count -eq 0) ("AC22 every HTTP call passes -TimeoutSec (unbounded: " + (@($unbounded | ForEach-Object { $_.Value.Trim() }) -join ' | ') + ")")
Assert (@([regex]::Matches($srcG,'\.Wait\(\s*\)')).Count -eq 0) "AC22 no .Wait() is called without a bound"

Write-Host "== V5: the GraphQL query surface the normalizer depends on =="
# Normalize-Widget reads fields that must actually be REQUESTED. A dropped selection would fail only
# against the live API, which no offline suite exercises -- so pin the query text itself.
$srcQ = Get-Content (Join-Path $PSScriptRoot '..\skill\scripts\Get-SwydoReport.ps1') -Raw
foreach($need in @('dateRange','widgetTemplate{id linked}','parts{id provider{id name} dataSource{id}}','sections{id name isHidden}')){
  Assert ($srcQ -match [regex]::Escape($need)) "V5 the GraphQL query still requests '$need' (Normalize-Widget reads it)"
}
Assert ($srcQ -match 'data\(first:__N__,after:\$after,socketId:\$sid') "V5 the data selection keeps its pagination + socket args"

Write-Host "== ANLZ-aCandidTally-1 S1/AC22: the key space has exactly ONE definition =="
# S1 moved Uniq-Key and Get-UniqKeySeq into _KeySpace.ps1 and deleted the extractor's copies. A
# re-added local copy would SHADOW globally rather than fail, and a sequence-equality assertion
# would then compare one surviving definition against itself, so identity is asserted on the
# defining FILE instead. Mirrors the in-tree precedent in Test-Ledger.ps1.
. "$PSScriptRoot\..\skill\scripts\Analyze-SwydoReport.ps1" -DefineOnly
foreach($fn in 'Uniq-Key','Get-UniqKeySeq'){
  $src = (Get-Command $fn).ScriptBlock.File
  Assert ($src -like '*_KeySpace.ps1') "AC22 $fn is defined in _KeySpace.ps1 and nowhere else (got '$src')"
}
# And the analyzer's resolver derives the extractor's own key sequence, exercised through both tiers
# of Uniq-Key plus the blank-name and blank-name-and-id fallbacks.
$acMets = @(
  [pscustomobject]@{name='Clicks';    id='google-adwords:clicks'},
  [pscustomobject]@{name='Clicks';    id='facebook-ads:clicks'},
  [pscustomobject]@{name='clicks';    id='bing-ads:clicks'},
  [pscustomobject]@{name='';          id='google-adwords:impressions'},
  [pscustomobject]@{name='';          id=''}
)
$acW = [pscustomobject]@{ metrics=$acMets }
Resolve-CellKeys $acW
# Get-UniqKeySeq returns a unary-comma-wrapped array for a caller that indexes it directly, so an
# @()-wrap here would yield ONE element holding the array. Take it as-is, exactly as the resolver does.
$acSeq = Get-UniqKeySeq $acMets
$acStamped = @($acW.metrics | ForEach-Object { $_.cellKey })
Assert (($acSeq -join '|') -eq ($acStamped -join '|')) "AC22 Resolve-CellKeys stamps exactly the extractor's key sequence (got '$($acStamped -join '|')')"
Assert ($acStamped[1] -eq 'Clicks [facebook-ads:clicks]') "AC22 an exact duplicate name is id-suffixed"
Assert ($acStamped[2] -eq 'clicks [bing-ads:clicks]') "AC22 a CASE-ONLY duplicate is a collision too ([ordered] compares case-insensitively)"
Assert ($acStamped[3] -eq 'google-adwords:impressions') "AC22 a blank name falls back to the id"
Assert ($acStamped[4] -eq 'col4') "AC22 blank name AND blank id falls back to col<idx>"
# Idempotence: a second pass must not re-derive or double-suffix.
Resolve-CellKeys $acW
Assert ((@($acW.metrics | ForEach-Object { $_.cellKey }) -join '|') -eq ($acSeq -join '|')) "AC22 Resolve-CellKeys is idempotent"

Write-Host "== EXTR-aUniformLattice-1: proven compare window =="
# AC1/AC2/AC3: the previous-window arithmetic, exact on every boundary.
$pvw1 = Get-PreviousWindow '2026-07-01' '2026-07-31'
Assert ($pvw1.start -eq '2026-05-31' -and $pvw1.end -eq '2026-06-30' -and $pvw1.lengthDays -eq 31) "AC1 Jul => May31..Jun30, len 31"
$pvw2 = Get-PreviousWindow '2026-07-15' '2026-07-15'
Assert ($pvw2.start -eq '2026-07-14' -and $pvw2.end -eq '2026-07-14' -and $pvw2.lengthDays -eq 1) "AC2 one-day primary"
$pvw3 = Get-PreviousWindow '2026-01-01' '2026-01-31'
Assert ($pvw3.start -eq '2025-12-01' -and $pvw3.end -eq '2025-12-31') "AC2 year boundary"
$pvw4 = Get-PreviousWindow '2028-02-01' '2028-02-29'
Assert ($pvw4.start -eq '2028-01-03' -and $pvw4.end -eq '2028-01-31' -and $pvw4.lengthDays -eq 29) "AC2 leap February"
$pvw5 = Get-PreviousWindow '2026-07-15' '2026-08-14'
Assert ($pvw5.start -eq '2026-06-14' -and $pvw5.end -eq '2026-07-14') "AC2 non-calendar-aligned primary"
Assert ($null -eq (Get-PreviousWindow '2026-07-31' '2026-07-01')) "AC1 end-before-start => null, no throw"
Assert ($null -eq (Get-PreviousWindow 'garbage' '2026-07-01')) "AC1 unparseable => null, no throw"
# AC3: adjacency holds on the whole emitted domain
foreach($pair in @(@('2026-07-01','2026-07-31'),@('2026-01-01','2026-01-31'),@('2028-02-01','2028-02-29'),@('2026-07-15','2026-08-14'),@('2026-07-15','2026-07-15'))){
  $pw = Get-PreviousWindow $pair[0] $pair[1]
  $inv=[Globalization.CultureInfo]::InvariantCulture
  $pe=[datetime]::ParseExact($pw.end,'yyyy-MM-dd',$inv).AddDays(1).ToString('yyyy-MM-dd',$inv)
  Assert ($pe -eq $pair[0]) "AC3 adjacency: prevEnd+1 == primaryStart for $($pair[0])"
}
# AC4: the compare builder, and its refusal outside the proven region
$cp = New-ComparePeriodFrom '2026-05-31' '2026-07-01'
Assert ($cp.comparePeriod.start -eq '2026-05-31' -and $cp.comparePeriod.type -eq 'FROM') "AC4 builds {start,FROM}"
Assert ($null -eq $cp.parentComparePeriod) "AC4 parentComparePeriod null"
$threw=$false; try { New-ComparePeriodFrom '2026-08-01' '2026-07-01' } catch { $threw=$true }
Assert $threw "AC4 REFUSES a start at/after the primary start (D3b adjacency invariant)"
$threw2=$false; try { New-ComparePeriodFrom 'nope' '2026-07-01' } catch { $threw2=$true }
Assert $threw2 "AC4 throws on an unparseable start"
# AC5: resolver domain
$rs = Resolve-ReportPeriod ([pscustomobject]@{ primary=[pscustomobject]@{ start='2026-07-01'; end='2026-07-31'; type='STATIC' } }) (New-Object DateTime(2026,8,5))
Assert ($rs.rule -eq 'static' -and $rs.primary.startDate -eq '2026-07-01' -and $rs.primary.endDate -eq '2026-07-31') "AC5 STATIC resolves to its own dates"
Assert ($rs.resolverVersion -eq 2) "AC5 resolverVersion 2"
# AC6: culture-proof
$old=[Threading.Thread]::CurrentThread.CurrentCulture
try {
  [Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('de-DE')
  $pvwc = Get-PreviousWindow '2026-07-01' '2026-07-31'
  $rc = Resolve-ReportPeriod ([pscustomobject]@{ primary=[pscustomobject]@{ start='2026-07-01'; end='2026-07-31'; type='STATIC' } }) (New-Object DateTime(2026,8,5))
  Assert ($pvwc.start -eq '2026-05-31' -and $pvwc.end -eq '2026-06-30') "AC6 Get-PreviousWindow is culture-proof (de-DE)"
  Assert ($rc.primary.startDate -eq '2026-07-01') "AC6 Resolve-ReportPeriod is culture-proof (de-DE)"
} finally { [Threading.Thread]::CurrentThread.CurrentCulture=$old }
# D7 divergence detection
Assert (Test-SameComparePeriod (New-ComparePeriodFrom '2026-05-31' '2026-07-01') (New-ComparePeriodFrom '2026-05-31' '2026-07-01')) "D7 identical FROM specs are equivalent"
Assert (-not (Test-SameComparePeriod ([pscustomobject]@{comparePeriod=[pscustomobject]@{period='previousMonth';type='PERIOD'}}) (New-ComparePeriodFrom '2026-05-31' '2026-07-01'))) "D7 a PERIOD enum is NOT equivalent to our FROM window"
Assert (-not (Test-SameComparePeriod ([pscustomobject]@{comparePeriod=[pscustomobject]@{start='2026-06-24';type='FROM'}}) (New-ComparePeriodFrom '2026-05-31' '2026-07-01'))) "D7 a different FROM start is NOT equivalent (the shipped defect)"
Assert (-not (Test-SameComparePeriod $null (New-ComparePeriodFrom '2026-05-31' '2026-07-01'))) "D7 null saved spec is not equivalent"
# AC11: $script:cp must stay the saved spec -- the trend path and field probe inherit it
$srcP = Get-Content (Join-Path $PSScriptRoot '..\skill\scripts\Get-SwydoReport.ps1') -Raw
Assert ($srcP -match '\$script:cp\s*=\s*\$s\.compareDateRange') "AC11 script:cp still holds the report's SAVED compare spec"
Assert (-not ($srcP -match '\$script:cp\s*=\s*\$script:reportCp')) "AC11 the computed compare never overwrites script:cp"
# NB: the patterns below avoid a literal dollar-w token, which ps-hygiene cannot tell apart
# from an identifier when it appears inside a quoted string.
Assert ($srcP -match 'Fetch-Widget [^\r\n]*cpForFetch') "AC11 the report fetch passes an EXPLICIT compare, not the inherit default"
$trendNulls = @([regex]::Matches($srcP,'Fetch-Widget [^\r\n]*New-RelDateRange[^\r\n]*')).Count
Assert ($trendNulls -ge 1) "AC11 trend fetches still pass \$null and inherit the saved spec"

Write-Host "== EXTR month compare: previous calendar month, proven or fallen back =="
# MC1: Get-PreviousCalendarMonth
$mc = Get-PreviousCalendarMonth '2026-01-01'
Assert ($mc.start -eq '2025-12-01' -and $mc.end -eq '2025-12-31' -and $mc.lengthDays -eq 31) "MC1 January => the whole previous December (year boundary)"
$mc = Get-PreviousCalendarMonth '2028-03-01'
Assert ($mc.start -eq '2028-02-01' -and $mc.end -eq '2028-02-29' -and $mc.lengthDays -eq 29) "MC1 March in a leap year => Feb 1..29, 29 days"
$mc = Get-PreviousCalendarMonth '2026-03-01'
Assert ($mc.start -eq '2026-02-01' -and $mc.end -eq '2026-02-28' -and $mc.lengthDays -eq 28) "MC1 March in a non-leap year => Feb 1..28, 28 days"
$mc = Get-PreviousCalendarMonth '2026-11-01'
Assert ($mc.start -eq '2026-10-01' -and $mc.end -eq '2026-10-31' -and $mc.lengthDays -eq 31) "MC1 November => the whole 31-day October"
Assert ($null -eq (Get-PreviousCalendarMonth '2026-11-15')) "MC1 a start that is not the 1st => null"
Assert ($null -eq (Get-PreviousCalendarMonth 'garbage')) "MC1 garbage => null, no throw"
Assert ($null -eq (Get-PreviousCalendarMonth $null)) "MC1 null => null, no throw"
$oldMc=[Threading.Thread]::CurrentThread.CurrentCulture
try {
  [Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('de-DE')
  $mcC = Get-PreviousCalendarMonth '2026-11-01'
  Assert ($mcC.start -eq '2026-10-01' -and $mcC.end -eq '2026-10-31') "MC1 culture-proof (de-DE)"
} finally { [Threading.Thread]::CurrentThread.CurrentCulture=$oldMc }

# MC2: New-ComparePeriodPreviousMonth's shape
$pmCp = New-ComparePeriodPreviousMonth
Assert ($null -eq $pmCp.parentComparePeriod) "MC2 parentComparePeriod is null"
Assert ($pmCp.comparePeriod.type -eq 'PERIOD' -and $pmCp.comparePeriod.period -eq 'PREVIOUS_MONTH') "MC2 comparePeriod is {type:PERIOD, period:PREVIOUS_MONTH}"
Assert (-not ($pmCp.comparePeriod.PSObject.Properties.Name -contains 'start')) "MC2 no FROM start rides along"

# MC3: Test-SameComparePeriod with PERIOD specs
function PCp($period){ [pscustomobject]@{ parentComparePeriod=$null; comparePeriod=[pscustomobject]@{ type='PERIOD'; period=$period } } }
function PCpNoPeriod { [pscustomobject]@{ parentComparePeriod=$null; comparePeriod=[pscustomobject]@{ type='PERIOD' } } }
Assert (Test-SameComparePeriod (PCp 'PREVIOUS_MONTH') (New-ComparePeriodPreviousMonth)) "MC3 equal PERIOD specs are equivalent"
Assert (Test-SameComparePeriod (PCp 'previousMonth') (New-ComparePeriodPreviousMonth)) "MC3 a saved 'previousMonth' matches our 'PREVIOUS_MONTH' (case + underscore)"
Assert (Test-SameComparePeriod (PCp 'previous_month') (PCp 'PREVIOUSMONTH')) "MC3 underscore placement does not matter"
Assert (-not (Test-SameComparePeriod (PCp 'PREVIOUS_QUARTER') (New-ComparePeriodPreviousMonth))) "MC3 a different PERIOD is not equivalent"
Assert (-not (Test-SameComparePeriod (PCpNoPeriod) (PCpNoPeriod))) "MC3 two PERIOD specs with NO period are not equivalent"
Assert (-not (Test-SameComparePeriod (PCp '') (PCp ''))) "MC3 two empty periods are not equivalent"
Assert (-not (Test-SameComparePeriod (PCp $null) (New-ComparePeriodPreviousMonth))) "MC3 a null period on one side is not equivalent"
Assert (-not (Test-SameComparePeriod (PCp '_') (PCp '__'))) "MC3 an all-underscore period is empty, not equivalent"
Assert (-not (Test-SameComparePeriod (New-ComparePeriodPreviousMonth) (New-ComparePeriodFrom '2026-10-02' '2026-11-01'))) "MC3 PERIOD vs FROM is still a divergence"

# MC4: the month-path gate
function ResRP($start,$end){ (Resolve-ReportPeriod ([pscustomobject]@{ primary=[pscustomobject]@{ start=$start; end=$end; type='STATIC' } }) (New-Object DateTime(2026,12,7))).primary }
$rpQ = (Resolve-ReportPeriod (DR -1 'quarter' 'RELATIVE') (New-Object DateTime(2026,12,7))).primary
Assert ($null -eq (Get-MonthCompareWindow $rpQ 'computed')) "MC4 a quarter does not take the month path"
Assert ($null -eq (Get-MonthCompareWindow (ResRP '2026-11-01' '2026-11-15') 'computed')) "MC4 a partial-month STATIC does not take the month path"
Assert ($null -eq (Get-MonthCompareWindow (ResRP '2026-11-05' '2026-11-30') 'computed')) "MC4 a STATIC month not starting on the 1st does not take the month path"
Assert ($null -eq (Get-MonthCompareWindow (ResRP '2026-10-01' '2026-11-30') 'computed')) "MC4 a multi-month STATIC does not take the month path"
$gFull = Get-MonthCompareWindow (ResRP '2026-11-01' '2026-11-30') 'computed'
Assert ($gFull.start -eq '2026-10-01' -and $gFull.end -eq '2026-10-31') "MC4 a full-month STATIC takes the month path (Oct 1..31)"
$rpM = (Resolve-ReportPeriod (DR -1 'month' 'RELATIVE') (New-Object DateTime(2026,12,7))).primary
$gRel = Get-MonthCompareWindow $rpM 'computed'
Assert ($gRel.start -eq '2026-10-01' -and $gRel.end -eq '2026-10-31') "MC4 a RELATIVE month/-1 takes the month path"
Assert ($null -eq (Get-MonthCompareWindow (ResRP '2026-11-01' '2026-11-30') 'untrusted')) "MC4 an untrusted basis never takes the month path"
Assert ($null -eq (Get-MonthCompareWindow $null 'computed')) "MC4 no resolved primary => no month path"

# MC5: run state on the month path, and its reversal on every non-proven path
function Set-MonthRunState($start,$end){
  $rpx = ResRP $start $end
  $pwx = Get-PreviousWindow $rpx.startDate $rpx.endDate
  $script:reportCp = New-ComparePeriodFrom $pwx.start $rpx.startDate
  $script:compareBasis = 'computed'
  $script:periodResolved = [ordered]@{ current=[ordered]@{ start=$rpx.startDate; end=$rpx.endDate }; previous=[ordered]@{ start=$pwx.start; end=$pwx.end }
    lengthDays=[int]$pwx.lengthDays; currentLengthDays=[int]$pwx.lengthDays; previousLengthDays=[int]$pwx.lengthDays; basis='previous-period'; anchorDate='2026-12-07' }
  $script:monthCompare=$false; $script:monthCompareFallback=$null; $script:sameLengthCp=$script:reportCp; $script:sameLengthPrev=$null
  $g = Get-MonthCompareWindow $rpx $script:compareBasis
  if($g){ Enter-MonthComparePath $g }
}
Set-MonthRunState '2026-11-01' '2026-11-30'
Assert ($script:monthCompare -and $script:periodResolved.basis -eq 'previous-calendar-month') "MC5 a full month enters the month path"
Assert ($script:periodResolved.previous.start -eq '2026-10-01' -and $script:periodResolved.previous.end -eq '2026-10-31') "MC5 previous is the whole of October"
Assert ($script:periodResolved.lengthDays -eq 30 -and $script:periodResolved.currentLengthDays -eq 30 -and $script:periodResolved.previousLengthDays -eq 31) "MC5 lengthDays/currentLengthDays=30, previousLengthDays=31"
Assert ($script:reportCp.comparePeriod.type -eq 'PERIOD' -and $script:sameLengthCp.comparePeriod.start -eq '2026-10-02') "MC5 reportCp is PREVIOUS_MONTH; sameLengthCp keeps FROM 2026-10-02"
Set-CompareBasisUntrusted
Assert ($script:compareBasis -eq 'untrusted') "MC5 D6 flip: compareBasis is untrusted"
Assert ($script:periodResolved.basis -eq 'previous-period') "MC5 D6 flip: basis back to previous-period"
Assert ($script:periodResolved.previous.start -eq '2026-10-02' -and $script:periodResolved.previous.end -eq '2026-10-31') "MC5 D6 flip: previous back to the same-length window"
Assert ($script:periodResolved.previousLengthDays -eq $script:periodResolved.lengthDays) "MC5 D6 flip: previousLengthDays == lengthDays again"
Assert (-not $script:monthCompare) "MC5 D6 flip: monthCompare false"
Assert ([object]::ReferenceEquals($script:reportCp, $script:sameLengthCp)) "MC5 D6 flip: reportCp is the same-length compare"
Assert ($null -eq $script:monthCompareFallback) "MC5 D6 flip: no fallback note on top of the untrusted one"
Restore-SameLengthCompare
Assert ($script:periodResolved.previous.start -eq '2026-10-02' -and $script:periodResolved.basis -eq 'previous-period') "MC5 Restore-SameLengthCompare is idempotent"
Set-MonthRunState '2026-11-01' '2026-11-15'
$prevBefore = $script:periodResolved.previous
Restore-SameLengthCompare
Assert ([object]::ReferenceEquals($script:periodResolved.previous, $prevBefore) -and $script:periodResolved.previousLengthDays -eq 15) "MC5 restore when the month path never ran keeps the same-length window"
$script:periodResolved = $null; $script:sameLengthCp = $null
$thr=$false; try { Set-CompareBasisUntrusted } catch { $thr=$true }
Assert ((-not $thr) -and $null -eq $script:reportCp) "MC5 untrusted from the start (no periodResolved) restores without throwing"

# MC6: the STATIC previous-month pull gets a VALID adjacent compare (the D3b invariant, pinned by AC4)
$psCp = $null; $thr=$false
try { $psCp = New-ComparePeriodFrom (Get-PreviousWindow '2026-10-01' '2026-10-31').start '2026-10-01' } catch { $thr=$true }
Assert ((-not $thr) -and $psCp.comparePeriod.start -eq '2026-08-31') "MC6 prev-month pull compare = FROM 2026-08-31 (adjacent to Oct 1)"
$thr=$false; try { [void](New-ComparePeriodFrom '2026-10-02' '2026-10-01') } catch { $thr=$true }
Assert $thr "MC6 the old shape (same-length FROM after the pull's start) is refused"

# MC7: D6b with a fake fetch. Witness objects carry ONE row; $flags marks a totals row.
function PW($cells,$compare,[switch]$Totals,[int]$Dims=0,[int]$ExtraRows=0){
  $edges=@(Node $cells $compare @{ t=[bool]$Totals; s=$false })
  for($i=0;$i -lt $ExtraRows;$i++){ $edges += (Node $cells $compare $null) }
  $dimsConn = FieldsConn @(for($d=0;$d -lt $Dims;$d++){ [pscustomobject]@{ id="d$d"; name="Day" } })
  W ([pscustomobject]@{ id='x'; dims=$dimsConn; data=[pscustomobject]@{ edges=$edges } })
}
# $table: widget id -> @{ M=<obj>; S=<obj>; P=<obj> }. M/S are told apart by the compare TYPE, P by a non-null dateRange.
$script:mpCalls = New-Object System.Collections.ArrayList
$mpFetch = {
  param($fw,$fdr,$fcp)
  $k = 'S'
  if($null -ne $fdr){ $k = 'P' } elseif([string]$fcp.comparePeriod.type -eq 'PERIOD'){ $k = 'M' }
  [void]$script:mpCalls.Add([pscustomobject]@{ id=[string]$fw.id; kind=$k; dr=$fdr; cp=$fcp })
  $e = $script:mpTable[[string]$fw.id]
  if($e){ return $e[$k] }
  return $null
}
$mpPrevDr = [pscustomobject]@{ parent=$null; primary=[pscustomobject]@{ start='2026-10-01'; end='2026-10-31'; type='STATIC' }; comparison=$null; baseDate=$null; timeZone=$null }
$mpPrevCp = New-ComparePeriodFrom '2026-08-31' '2026-10-01'
$mpSameCp = New-ComparePeriodFrom '2026-10-02' '2026-11-01'
function Run-MP($ids,$budget,$perWait){
  $script:mpCalls.Clear()
  if($null -eq $budget){ $budget = { 2147483647 } }
  if($null -eq $perWait){ $perWait = 90000 }
  $ws = @($ids | ForEach-Object { @{ id=$_; visual='KPI' } })
  return (Invoke-MonthCompareProbe -Widgets $ws -Fetch $mpFetch -PrevStaticDr $mpPrevDr -MonthCp (New-ComparePeriodPreviousMonth) `
            -SameLengthCp $mpSameCp -PrevStaticCp $mpPrevCp -BudgetLeftMs $budget -PerWidgetWaitMs $perWait)
}
$PROVE = @{ M=(PW @('Total',20417,0.05) @('Total',20417,0.05) -Totals); S=(PW @('Total',20270,0.05) @('Total',20270,0.05) -Totals); P=(PW @('Total',20417,0.05) $null -Totals) }
$SPARSE = @{ M=(PW @(5) @(5)); S=(PW @(5) @(5)); P=(PW @(5) $null) }

# proven
$script:mpTable = @{ A=$PROVE; B=$PROVE }
$r = Run-MP @('A','B')
Assert ($r.verdict -eq 'proven' -and $r.reason -eq 'proven' -and $r.widgetId -eq 'A' -and $r.metricIndex -eq 1) "MC7 proven: M==P on a discriminating cell (index 1)"
Assert ($r.monthValue -eq 20417 -and $r.sameLengthValue -eq 20270 -and $r.staticValue -eq 20417) "MC7 proven: carries the witness values for the console"
Assert (@($script:mpCalls | Where-Object { $_.id -eq 'B' }).Count -eq 0) "MC7 stops at the first proving witness"
$mCall = @($script:mpCalls | Where-Object { $_.kind -eq 'M' })[0]; $sCall = @($script:mpCalls | Where-Object { $_.kind -eq 'S' })[0]; $pCall = @($script:mpCalls | Where-Object { $_.kind -eq 'P' })[0]
Assert ($null -eq $mCall.dr -and $mCall.cp.comparePeriod.period -eq 'PREVIOUS_MONTH') "MC7 the PREVIOUS_MONTH value uses the production shape (dateRange null)"
Assert ($null -eq $sCall.dr -and $sCall.cp.comparePeriod.start -eq '2026-10-02') "MC7 the same-length discriminator uses the production shape too"
Assert ($pCall.dr.primary.type -eq 'STATIC' -and $pCall.cp.comparePeriod.start -eq '2026-08-31') "MC7 the STATIC previous-month pull sends its own valid adjacent compare"
# non-discriminating witness skipped (sparse provider: Oct 1-31 == Oct 2-31)
$script:mpTable = @{ A=$SPARSE; B=$PROVE }
$r = Run-MP @('A','B')
Assert ($r.verdict -eq 'proven' -and $r.widgetId -eq 'B') "MC7 a non-discriminating witness is skipped, the next one proves"
Assert (@($r.skipped) -contains 'A:non-discriminating') "MC7 the skipped widget is recorded"
$script:mpTable = @{ A=$SPARSE }
$r = Run-MP @('A')
Assert ($r.verdict -eq 'fallback' -and $r.reason -eq 'no-witness') "MC7 only non-discriminating witnesses => fallback (never proven on 5 = 5 = 5)"
# no totals row, many rows (by-day table): edges[0] is no longer a witness
$script:mpTable = @{ A=@{ M=(PW @(7) @(9) -ExtraRows 2); S=(PW @(7) @(8) -ExtraRows 2); P=(PW @(9) $null -ExtraRows 2) }; B=$PROVE }
$r = Run-MP @('A','B')
Assert ($r.widgetId -eq 'B' -and (@($r.skipped) -contains 'A:no-witness-row')) "MC7 a multi-row widget with no totals row is never a witness"
$script:mpTable = @{ A=@{ M=(PW @('d1',9) @('d0',9) -Dims 1); S=(PW @('d1',8) @('d0',8) -Dims 1); P=(PW @('d0',9) $null -Dims 1) }; B=$PROVE }
$r = Run-MP @('A','B')
Assert ($r.widgetId -eq 'B') "MC7 a single row of a DIMENSIONED widget is not a witness"
# misaligned shape skipped, not a mismatch
$script:mpTable = @{ A=@{ M=(PW @(1,2,3) @(10,20,30) -Totals); S=(PW @(1,2,3) @(10,21,30) -Totals); P=(PW @(10,99) $null -Totals) }; B=$PROVE }
$r = Run-MP @('A','B')
Assert ($r.verdict -eq 'proven' -and $r.widgetId -eq 'B' -and (@($r.skipped) -contains 'A:misaligned')) "MC7 a widget whose cell shapes differ is skipped, not a mismatch"
# aligned by index, floats with tolerance: the old first-numeric-cell rule paired different metrics here
$script:mpTable = @{ A=@{ M=(PW @('T',1,2) @('T',$null,(0.1+0.2)) -Totals); S=(PW @('T',1,2) @('T',$null,0.5) -Totals); P=(PW @('T',20417,0.3) $null -Totals) } }
$r = Run-MP @('A')
Assert ($r.verdict -eq 'proven' -and $r.metricIndex -eq 2) "MC7 cells compare at the SAME index, floats within tolerance (0.1+0.2 == 0.3)"
Assert (Test-ProbeNumberEqual 20417 20417.0) "MC7 an int and its double are equal"
Assert (-not (Test-ProbeNumberEqual 20417 20270)) "MC7 different integers are unequal"
Assert (-not (Test-ProbeNumberEqual 0.0123 0.0124)) "MC7 small rates that differ are unequal"
Assert (-not (Test-ProbeNumberEqual '5' 5)) "MC7 a string is never numeric evidence"
# real mismatch => fallback, and nothing after it is consulted
$script:mpTable = @{ A=@{ M=(PW @('T',19000) @('T',19000) -Totals); S=(PW @('T',20270) @('T',20270) -Totals); P=(PW @('T',20417) $null -Totals) }; B=$PROVE }
$r = Run-MP @('A','B')
Assert ($r.verdict -eq 'fallback' -and $r.reason -eq 'mismatch' -and $r.widgetId -eq 'A') "MC7 a real mismatch on an aligned, discriminating cell => fallback"
Assert (@($script:mpCalls | Where-Object { $_.id -eq 'B' }).Count -eq 0) "MC7 a mismatch stops the probe (a later match cannot outvote it)"
$script:mpTable = @{ A=@{ M=(PW @('T',20417,19000) @('T',20417,19000) -Totals); S=(PW @('T',20270,18000) @('T',20270,18000) -Totals); P=(PW @('T',20417,19999) $null -Totals) } }
$r = Run-MP @('A')
Assert ($r.reason -eq 'mismatch' -and $r.metricIndex -eq 2) "MC7 within one widget a mismatching cell beats a proving cell"
# no witness at all
$script:mpTable = @{}
$r = Run-MP @('A','B')
Assert ($r.verdict -eq 'fallback' -and $r.reason -eq 'no-witness' -and $r.tried -eq 2) "MC7 no witness (nothing came back) => fallback"
# at most 5 widgets
$script:mpTable = @{}; foreach($id in 'a','b','c','d','e','f','g'){ $script:mpTable[$id]=$SPARSE }
$r = Run-MP @('a','b','c','d','e','f','g')
Assert ($r.tried -eq 5 -and @($script:mpCalls | Where-Object { $_.id -in 'f','g' }).Count -eq 0) "MC7 tries at most 5 data widgets"
# budget
$script:mpTable = @{ A=$PROVE }
$r = Run-MP @('A') { 179999 } 90000
Assert ($r.verdict -eq 'fallback' -and $r.reason -eq 'budget' -and $script:mpCalls.Count -eq 0) "MC7 run budget under 2x the per-widget wait => skipped, no fetch, fallback"
$r = Run-MP @('A') { 180000 } 90000
Assert ($r.verdict -eq 'proven') "MC7 exactly 2x the per-widget wait is enough"
$script:mpBudgetCalls = 0
$script:mpTable = @{ A=$SPARSE; B=$PROVE }
$r = Run-MP @('A','B') { $script:mpBudgetCalls++; if($script:mpBudgetCalls -le 1){ 500000 } else { 1000 } } 90000
Assert ($r.reason -eq 'budget' -and $r.tried -eq 1 -and @($script:mpCalls | Where-Object { $_.id -eq 'B' }).Count -eq 0) "MC7 the budget is re-checked before every widget"
$r = Invoke-MonthCompareProbe -Widgets @(@{id='A';visual='KPI'}) -Fetch $mpFetch -PrevStaticDr $mpPrevDr -MonthCp (New-ComparePeriodPreviousMonth) -SameLengthCp $mpSameCp -PrevStaticCp $null -BudgetLeftMs { 2147483647 } -PerWidgetWaitMs 1
Assert ($r.verdict -eq 'fallback' -and $r.reason -eq 'no-probe-shape') "MC7 no valid STATIC-pull compare => fallback without fetching"

# MC8: the probes give the shared fetch state back
$script:connectCalls=0; $script:connectShouldWork=$true
$script:reconnects=1; $script:outstandingComputes=0; $script:lastFetchOutcome=@{ id='before' }
$snap = Get-ProbeFetchSnapshot
$script:reconnects=3; $script:lastFetchOutcome=@{ id='probe' }
Restore-ProbeFetchState $snap
Assert ($script:reconnects -eq 1 -and $script:lastFetchOutcome.id -eq 'before' -and $script:outstandingComputes -eq 0) "MC8 reconnect count and last outcome are restored"
Assert ($script:connectCalls -eq 0) "MC8 no reconnect when the probes left nothing running"
$script:reconnects=0; $script:outstandingComputes=0; $snap = Get-ProbeFetchSnapshot
$script:reconnects=3; $script:outstandingComputes=2
Restore-ProbeFetchState $snap
Assert ($script:connectCalls -eq 1 -and $script:outstandingComputes -eq 0 -and $script:reconnects -eq 0) "MC8 a probe compute left on the live socket is orphaned by a fresh socket, without spending a reconnect"
$script:connectCalls=0; $script:connectShouldWork=$false
$script:outstandingComputes=2
Restore-ProbeFetchState $snap
Assert ($script:outstandingComputes -eq 2) "MC8 if that reconnect fails the stale-verdict guard is kept, not zeroed"
$script:connectShouldWork=$true

# MC9: the single client-readable disclosure
$prFb = [ordered]@{ current=[ordered]@{ start='2026-11-01'; end='2026-11-30' }; previous=[ordered]@{ start='2026-10-02'; end='2026-10-31' }; lengthDays=30 }
$wFb = Get-CompareBasisWarning $prFb (PCp 'previousMonth') $mpSameCp $true
Assert ($wFb -like 'comparison basis: the full previous calendar month could not be confirmed, so this report compares 2026-11-01 to 2026-11-30 against the same-length window 2026-10-02 to 2026-10-31.*') "MC9 fallback warning is plain, dated and keeps the 'comparison basis:' prefix"
Assert ($wFb -match "The dashboard itself is set to 'previousMonth'") "MC9 the saved-setting divergence is folded into the SAME warning"
Assert ($wFb -notmatch 'widget|non-zero|20417') "MC9 no widget id, raw value or 'non-zero' reaches the client text"
$wFb2 = Get-CompareBasisWarning $prFb (New-ComparePeriodFrom '2026-10-02' '2026-11-01') $mpSameCp $true
Assert ($wFb2 -like 'comparison basis: the full previous*' -and $wFb2 -notmatch 'dashboard') "MC9 fallback with a matching saved spec still discloses, without the dashboard sentence"
$prOk = [ordered]@{ current=[ordered]@{ start='2026-11-01'; end='2026-11-30' }; previous=[ordered]@{ start='2026-10-01'; end='2026-10-31' } }
Assert ($null -eq (Get-CompareBasisWarning $prOk (PCp 'previousMonth') (New-ComparePeriodPreviousMonth) $false)) "MC9 proven month compare matching the saved 'previousMonth' => no warning"
$wDiv = Get-CompareBasisWarning $prOk (New-ComparePeriodFrom '2026-10-02' '2026-11-01') (New-ComparePeriodPreviousMonth) $false
Assert ($wDiv -like 'comparison basis: this report compares 2026-11-01 to 2026-11-30 against the preceding 2026-10-01 to 2026-10-31. The dashboard itself is set to a window starting 2026-10-02*') "MC9 the existing D7 divergence text is unchanged"

# MC10: run-body wiring the functions above cannot see
$srcM = Get-Content $srcPath -Raw
$iSnap = $srcM.IndexOf('$probeSnap = Get-ProbeFetchSnapshot'); $iD6 = $srcM.IndexOf('$vSaved  = Get-ProbeCurrentValue'); $iD6b = $srcM.IndexOf('$mres = Invoke-MonthCompareProbe'); $iRest = $srcM.IndexOf('Restore-ProbeFetchState $probeSnap'); $iMain = $srcM.IndexOf('$cpForFetch = $script:reportCp')
Assert ($iSnap -gt 0 -and $iSnap -lt $iD6 -and $iD6 -lt $iD6b -and $iD6b -lt $iRest -and $iRest -lt $iMain) "MC10 snapshot before D6, restore after D6b, both before the report fetch"
Assert ($srcM -match 'Get-ProbeCurrentValue \(Fetch-Widget \$pw0 \$script:dr \$script:sameLengthCp' -and $srcM -match 'Get-ProbeCurrentValue \(Fetch-Widget \$pw0 \$drStatic \$script:sameLengthCp') "MC10 D6 fetches with the same-length compare, never the unproven one"
Assert ($srcM -notmatch 'Fetch-Widget \$pw0 [^\r\n]*reportCp') "MC10 D6 no longer passes reportCp"
Assert ($srcM -match "if\(\`$script:monthCompare -and \`$script:compareBasis -eq 'computed'\)\{\s*\r?\n\s*\`$pmS") "MC10 D6b never runs once the basis is untrusted"
Assert ($srcM -match "if\(\`$script:compareBasis -eq 'untrusted'\)\{ Restore-SameLengthCompare") "MC10 pre-fetch invariant: an untrusted basis carries no month state"
Assert (@([regex]::Matches($srcM,"\`$script:compareBasis = 'untrusted'")).Count -eq 3) "MC10 'untrusted' is assigned only by the default, the startup catch (both before the month path) and Set-CompareBasisUntrusted"
Assert ($srcM -match 'New-ComparePeriodFrom \(Get-PreviousWindow \$pmS \$pmE\)\.start \$pmS') "MC10 the STATIC previous-month pull builds its own adjacent compare"
Assert ($srcM -notmatch '\$warnings \+= \$script:monthCompareFallback') "MC10 the fallback is not a second, raw warning"

Write-Host "== EXTR-aStrictSchema-1: schema drift fails fast; 4xx bodies are read =="
# 2026-10-06: Swydo dropped the socketId argument from Widget.fields. Every widget query then
# answered 400 GRAPHQL_VALIDATION_FAILED, Invoke-GQL read the drained stream as '', and the fetch
# loop waited out every budget on a populated report. AC1 pins the query; AC2-AC6 pin the HTTP path.
$srcS = Get-Content $srcPath -Raw
Assert (-not ($srcS -match 'fields\(socketId')) "AC1 no Widget.fields selection passes socketId"
Assert ($srcS -match 'metrics:fields\(type:METRIC\)') "AC1 the metric field list is still requested"
Assert ($srcS -match 'dims:fields\(type:DIMENSION\)') "AC1 the dimension field list is still requested"
foreach($c in @(Get-FieldProbeCandidates)){
  $usesSid = ([string]$c.sel -match '\$sid'); $declSid = ([string]$c.vars -like 'sid*')
  Assert ($usesSid -eq $declSid) ("AC1 probe candidate '" + $c.field + "' declares sid exactly when its selection uses it")
}

if(-not ('StrictSchemaFakeHttpEx' -as [type])){
  Add-Type -TypeDefinition 'public class StrictSchemaFakeHttpEx : System.Exception { public StrictSchemaFakeHttpEx(string m, object r) : base(m) { Response = r; } public object Response; }'
}
# An ErrorRecord shaped like PS 5.1's Invoke-WebRequest failure: the status on Exception.Response,
# the body (if any) ONLY in ErrorDetails, and a response stream that is already drained.
function New-StrictHttpError($code,$body,$streamBody){
  $sb = [string]$streamBody
  $resp = [pscustomobject]@{ StatusCode=$code; StreamBody=$sb }
  Add-Member -InputObject $resp -MemberType ScriptMethod -Name GetResponseStream -Value { New-Object IO.MemoryStream (,([Text.Encoding]::UTF8.GetBytes([string]$this.StreamBody))) }
  $ex = New-Object StrictSchemaFakeHttpEx ("The remote server returned an error: (" + $code + ")."), $resp
  $er = New-Object Management.Automation.ErrorRecord ($ex, 'WebCmdletWebResponseException', [Management.Automation.ErrorCategory]::InvalidOperation, $null)
  if($body){ $er.ErrorDetails = New-Object Management.Automation.ErrorDetails ([string]$body) }
  return $er
}
# message and originalMessage differ on purpose, so AC2 proves WHICH one the error carries.
$VALIDATION_400 = '{"errors":[{"message":"errors:validation failed","extensions":{"code":"GRAPHQL_VALIDATION_FAILED","originalMessage":"Unknown argument \"socketId\" on field \"Widget.fields\"."}}]}'
$USERINPUT_400  = '{"errors":[{"message":"bad range","extensions":{"code":"BAD_USER_INPUT"}}]}'

& {
  # Child scope: the REAL Invoke-GQL / Invoke-ProbeRequest (earlier sections mocked them) are
  # defined only inside this block. Only FUNCTIONS are isolated: the dot-source re-runs the
  # extractor's top-level $script: assignments and this block's own $script: writes persist, so a
  # section appended after this one must re-establish any $script: state it relies on.
  . $srcPath -DefineOnly
  function Connect-Ws { $script:pendingRecv=$null; $script:socketId='sock-reconnected'; return $true }
  $script:jwt='test-jwt'; $script:jwtAt=Get-Date
  # Each Invoke-WebRequest call consumes the next planned answer: an ErrorRecord is thrown, a
  # string is returned as a 200 response's Content.
  function Invoke-WebRequest {
    $script:iwrCalls = $script:iwrCalls + 1
    $next = $script:iwrPlan[[math]::Min($script:iwrCalls, $script:iwrPlan.Count) - 1]
    if($next -is [Management.Automation.ErrorRecord]){ throw $next }
    return [pscustomobject]@{ StatusCode=200; Content=[string]$next }
  }
  function Use-Plan($items){ $script:iwrCalls=0; $script:iwrPlan=@($items) }

  # AC2: a validation failure ends the run at once with Swydo's own message - no retry, no wait.
  Use-Plan @((New-StrictHttpError 400 $VALIDATION_400 ''))
  $msg=$null; try { [void](Invoke-GQL 'query{x}' @{}) } catch { $msg=[string]$_.Exception.Message }
  Assert ($null -ne $msg) "AC2 a GRAPHQL_VALIDATION_FAILED 400 throws"
  Assert ($msg -match 'GRAPHQL_VALIDATION_FAILED' -and $msg -match 'Unknown argument "socketId" on field "Widget.fields"') "AC2 the error carries Swydo's originalMessage (got '$msg')"
  Assert ($msg -notmatch 'errors:validation failed') "AC2 originalMessage is preferred over the prefixed message"
  Assert ($script:iwrCalls -eq 1) "AC2 a validation failure is not retried (calls=$($script:iwrCalls))"
  Use-Plan @((New-StrictHttpError 400 $VALIDATION_400 ''))
  $msgN=$null; try { [void](Invoke-GQL 'query{x}' @{} -NoRetry) } catch { $msgN=[string]$_.Exception.Message }
  Assert ($msgN -match 'GRAPHQL_VALIDATION_FAILED') "AC2 the -NoRetry startup path throws the same validation error"

  # AC3: any other 4xx body is still returned as DATA, read from ErrorDetails rather than the stream.
  Use-Plan @((New-StrictHttpError 400 $USERINPUT_400 ''))
  $r3 = Invoke-GQL 'query{x}' @{}
  Assert (($r3 -is [string]) -and ($r3 -match 'BAD_USER_INPUT')) "AC3 a non-validation 4xx body comes back as data (got '$r3')"
  Assert ($script:iwrCalls -eq 1) "AC3 a 4xx with a body is answered, not retried"

  # AC4: an EMPTY body is a fault, never an empty widget - for a 4xx and for a 200 alike.
  Use-Plan @((New-StrictHttpError 400 '' ''))
  $r4 = Invoke-GQL 'query{x}' @{}
  Assert (Test-FetchFailed $r4) "AC4 a 4xx with no body is a fetch failure"
  Assert ($script:iwrCalls -eq 3) "AC4 a body-less 4xx is retried to the transport budget (calls=$($script:iwrCalls))"
  Assert ([string]$r4.lastError -match 'HTTP 400 with empty body') "AC4 the failure names the status (got '$($r4.lastError)')"
  Use-Plan @('')
  $r4b = Invoke-GQL 'query{x}' @{}
  Assert ((Test-FetchFailed $r4b) -and ([string]$r4b.lastError -match 'empty response body')) "AC4 an empty 200 is a fetch failure"
  Use-Plan @('', (RowsJson 2))
  $r4c = Invoke-GQL 'query{x}' @{}
  Assert ((-not (Test-FetchFailed $r4c)) -and ((Count-Edges ($r4c | ConvertFrom-Json)) -eq 2)) "AC4 an empty 200 followed by data recovers on retry"
  Use-Plan @('')
  $thrown=$false; try { [void](Invoke-GQL 'query{x}' @{} -NoRetry) } catch { $thrown=$true }
  Assert $thrown "AC4 an empty 200 on the -NoRetry startup path throws"
  Use-Plan @((New-StrictHttpError 400 '' ''), (RowsJson 1))
  $r4d = Invoke-GQL 'query{x}' @{}
  Assert ((-not (Test-FetchFailed $r4d)) -and ((Count-Edges ($r4d | ConvertFrom-Json)) -eq 1)) "AC4 an empty 4xx followed by data recovers on retry"
  Use-Plan @((New-StrictHttpError 400 '' $USERINPUT_400))
  $r4e = Invoke-GQL 'query{x}' @{}
  Assert (($r4e -is [string]) -and ($r4e -match 'BAD_USER_INPUT')) "AC4 a body only in the stream (no ErrorDetails) is still read through Invoke-GQL"

  # AC8: only a JSON 4xx is data. A 5xx/429 or a non-JSON page is a retryable fault - returned as
  # data it would make the caller's ConvertFrom-Json throw and end the run (review finding F1).
  Use-Plan @((New-StrictHttpError 502 '<html><body>502 Bad Gateway</body></html>' ''))
  $r8 = Invoke-GQL 'query{x}' @{}
  Assert ((Test-FetchFailed $r8) -and ([string]$r8.lastError -match 'HTTP 502 with a non-JSON body')) "AC8 an HTML 502 is a fetch failure, not data (got '$($r8.lastError)')"
  Assert ($script:iwrCalls -eq 3) "AC8 the 502 is retried to the transport budget"
  Assert ([string]$r8.lastError -notmatch 'Bad Gateway') "AC8 the failure does not echo the upstream page"
  Use-Plan @((New-StrictHttpError 429 '{"errors":[{"message":"slow down"}]}' ''), (RowsJson 1))
  $r8b = Invoke-GQL 'query{x}' @{}
  Assert ((-not (Test-FetchFailed $r8b)) -and ((Count-Edges ($r8b | ConvertFrom-Json)) -eq 1)) "AC8 a 429 is retried and recovers, even with a JSON body"
  Use-Plan @((New-StrictHttpError 503 '{"errors":[{"message":"down"}]}' ''))
  $r8c = Invoke-GQL 'query{x}' @{}
  Assert ((Test-FetchFailed $r8c) -and ([string]$r8c.lastError -match '^HTTP 503$')) "AC8 a JSON 5xx is a fetch failure too"
  Use-Plan @((New-StrictHttpError 400 'GRAPHQL_VALIDATION_FAILED but not json' ''))
  $m8=$null; try { [void](Invoke-GQL 'query{x}' @{}) } catch { $m8=[string]$_.Exception.Message }
  Assert ($m8 -match 'GRAPHQL_VALIDATION_FAILED\): GRAPHQL_VALIDATION_FAILED but not json') "AC2 an unparseable validation body still reaches the message (got '$m8')"

  # AC5: Get-HttpErrorBody prefers ErrorDetails, falls back to the stream, and never throws.
  Assert ((Get-HttpErrorBody (New-StrictHttpError 400 'from-details' 'from-stream') ([pscustomobject]@{})) -eq 'from-details') "AC5 ErrorDetails wins over the stream"
  $erS = New-StrictHttpError 400 '' 'from-stream'
  Assert ((Get-HttpErrorBody $erS $erS.Exception.Response) -eq 'from-stream') "AC5 the stream is the fallback when ErrorDetails is empty"
  Assert ((Get-HttpErrorBody $null $null) -eq '') "AC5 no record and no response => '' without throwing"

  # AC6: the field probe now sees the 400 body it previously read as '' (its verdict needs it).
  # The fixture is Swydo's live shape (2026-10-06), whose message names the offending argument.
  $LIVE_400 = '{"errors":[{"message":"errors:Unknown argument \"socketId\" on field \"Widget.fields\".","extensions":{"code":"GRAPHQL_VALIDATION_FAILED","originalMessage":"Unknown argument \"socketId\" on field \"Widget.fields\"."}}]}'
  Use-Plan @((New-StrictHttpError 400 $LIVE_400 ''))
  $pr = Invoke-ProbeRequest 'query{x}' @{}
  Assert ($pr.status -eq 400 -and ([string]$pr.body -match 'GRAPHQL_VALIDATION_FAILED')) "AC6 Invoke-ProbeRequest reads the 400 body from ErrorDetails"
  Assert ((Get-FieldProbeVerdict $pr.status $pr.body 'socketId').present -eq $false) "AC6 the probe verdict is positive-evidence absent, not unknown"

  # AC7: end to end, a validation failure stops Fetch-Widget instead of burning its budget.
  Reset-FetchState
  $script:fetchPlan = Get-FetchPlan 30; $script:runWaitCapSec=60; $script:socketId='sock1'
  $script:ws = New-FakeWs
  Use-Plan @((New-StrictHttpError 400 $VALIDATION_400 ''))
  $sw7 = [Diagnostics.Stopwatch]::StartNew()
  $m7=$null; try { [void](Fetch-Widget @{ id='w'; visual='KPI' } $null $null @{ plan=$script:fetchPlan; maxWaitSec=30 }) } catch { $m7=[string]$_.Exception.Message }
  $sw7.Stop()
  Assert ($m7 -match 'GRAPHQL_VALIDATION_FAILED') "AC7 Fetch-Widget surfaces the validation error"
  Assert ($sw7.ElapsedMilliseconds -lt 5000) "AC7 and does so without waiting out the 30 s widget budget (took $($sw7.ElapsedMilliseconds) ms)"
}
# ===================== EXTR-aPrevPass-1: previous-period pass (offline, synthetic objects) =====================
Write-Host "== EXTR-aPrevPass-1: Test-PrevPassAdditive parity with the analyzer (Test-Additive AND Test-Summable) =="
$ppIds = @(
  # the review's examples
  'google-adwords:value_per_conversion','ga4:screenPageViewsPerSession','google-analytics-4:screenPageViewsPerSession','ga4:sessionConversionRate',
  'google-analytics-4:sessionConversionRate','facebook-ads:costPerActionType::link_click','facebook-ads:costPerActionType::lead',
  # metric ids used across the test fixtures
  'bing-ads:clicks','bing-ads:ctr','bing-ads:impressions','bing-ads:return_on_ad_spend','bing-ads:spend','email:open_rate','email:unsubscribe_rate',
  'facebook-ads:actionValues::purchase','facebook-ads:actions::lead','facebook-ads:actions::link_click','facebook-ads:clicks','facebook-ads:conversions',
  'facebook-ads:cpc','facebook-ads:ctr','facebook-ads:ctrLink','facebook-ads:impressions','facebook-ads:inline_link_click_ctr','facebook-ads:reach','facebook-ads:spend',
  'g:clicks','g:cost','ga4:activeUsers','ga4:bounce_rate','ga4:engagement_rate','ga4:engagement_time_micros','ga4:eventsPerSession','ga4:events_per_session_rate','ga4:sessions',
  'google-adwords:1cc58fab:search_impression_share','google-adwords:5f491ddf:search_exact_match_impression_share','google-adwords:active_view_non_viewable_impression_rate',
  'google-adwords:all_conversions','google-adwords:all_conversions_value','google-adwords:average_cpc','google-adwords:average_cpm','google-adwords:clicks',
  'google-adwords:conversion_rate','google-adwords:conversions','google-adwords:conversions_value','google-adwords:conversions_value_micros','google-adwords:cost',
  'google-adwords:cost_micros','google-adwords:cost_per_conversion','google-adwords:ctr','google-adwords:impression_share','google-adwords:impressions',
  'google-adwords:interaction_rate','google-adwords:link_clicks','google-adwords:quality_info_quality_score','google-adwords:revenue','google-adwords:roas',
  'google-adwords:search_exact_match_impression_share','google-adwords:search_impression_share','google-adwords:search_lost_is_budget','google-adwords:target_cpa',
  'google-adwords:target_roas','google-adwords:value_per_all_conversions','google-adwords:video_view_rate','google-analytics-4:activeUsers','google-analytics-4:cpc',
  'google-analytics-4:engagement_time_micros','google-analytics-4:eventValue','google-analytics-4:newUsers','google-analytics-4:sessions','google-analytics-4:totalUsers',
  'google-analytics-4:users','linkedin-ads:cpc','mailchimp:opens','mailchimp:sends','microsoft-advertising:average_cpc','microsoft-advertising:clicks',
  'microsoft-advertising:cost_micros','pinterest:cpm','provb:leads','provc:leads','semrush:clicks','semrush:impressions','seo:average_position','shopify:conversions',
  'shopify:orders','shopify:revenue','shopify:sessions','shopify:total_sales_micros','someads:cost','tiktok-ads:spend','x:amount_spent','x:aov','x:average_cpc',
  'x:average_impression_frequency_per_user','x:average_position','x:bounces','x:budget','x:clicks','x:conversion_rate','x:conversions','x:conversions_value',
  'x:conversions_value_micros','x:cost','x:cost_micros','x:cost_per_conversion','x:cpl','x:cpm','x:ctr','x:exchange_rate','x:frequency','x:impression_share',
  'x:impressions','x:keyword_ranking','x:orders','x:position','x:purchase_roas','x:quality_score','x:reach','x:roas','x:search_lost_is_budget','x:sessions',
  'x:some_unknown_metric','x:spend','x:uniqueUsers','x:unique_visitors','x:value','x:value_per_conversion','x:websitePurchaseRoas','x:y'
)
# The analyzer is dot-sourced in a CHILD scope, so its functions never shadow the extractor's here.
$ppAnz = & { param($ids) . "$PSScriptRoot\..\skill\scripts\Analyze-SwydoReport.ps1" -DefineOnly; $h=@{}; foreach($i in $ids){ $h[$i]=[bool]((Test-Additive $i) -and (Test-Summable $i)) }; $h } $ppIds
Assert ($ppAnz.Count -eq @($ppIds | Sort-Object -Unique).Count) "AP0 the analyzer verdicts were computed for every id ($($ppAnz.Count))"
$ppDiff = @($ppIds | Where-Object { [bool](Test-PrevPassAdditive $_) -ne [bool]$ppAnz[$_] })
Assert ($ppDiff.Count -eq 0) "AP1 extractor and analyzer agree on every id (differ: $($ppDiff -join ', '))"
foreach($ppNo in @('google-adwords:value_per_conversion','ga4:screenPageViewsPerSession','ga4:sessionConversionRate','facebook-ads:costPerActionType::link_click','google-analytics-4:totalUsers','google-adwords:conversion_rate')){
  Assert (-not (Test-PrevPassAdditive $ppNo)) "AP2 '$ppNo' is NOT summed, so a missing current value is null, not 0"
}
foreach($ppYes in @('google-adwords:conversions','google-adwords:cost_micros','ga4:sessions','facebook-ads:actions::link_click','google-adwords:all_conversions_value')){
  Assert (Test-PrevPassAdditive $ppYes) "AP2 '$ppYes' is summed, so a missing current value is 0"
}
Assert (-not (Test-PrevPassAdditive $null)) "AP2 a null id is not summed"

Write-Host "== EXTR-aPrevPass-1: time dimensions =="
foreach($ppT in @('Month','Week','Date','Day','Quarter','Year','Hour','Hour of day','Day of week','Year month','yearMonth','ISO week','Fiscal year')){
  Assert (Test-PrevPassTimeDimension @($ppT)) "AT1 '$ppT' is a time dimension for the pass"
}
foreach($ppT in @('Campaign','Conversion action name','Update','Days to conversion','Keyword','Device')){
  Assert (-not (Test-PrevPassTimeDimension @($ppT))) "AT2 '$ppT' is not a time dimension"
}
Assert (Test-PrevPassTimeDimension (Get-PrevPassDimTerms @('Period') @('google-analytics-4:yearMonth'))) "AT3 a renamed time dimension is caught by its field id"
Assert (-not (Test-TrendTimeWidget @('Quarter'))) "AT4 the trend detector stays month/week/date/day (a Quarter table is not a month series)"

# ---- fixtures: one dimension (conversion action, cells carry an id), metrics conversions + conversion_rate ----
$ppSrc = [pscustomobject]@{ parts=@([pscustomobject]@{ id='pt1'; provider=[pscustomobject]@{ id='google-adwords'; name='Google Ads' }; dataSource=$null }) }
$ppMetIds = @('google-adwords:conversions','google-adwords:conversion_rate')
$ppParent = [pscustomobject]@{ primary=[pscustomobject]@{ type='PARENT' } }
function PpCell($label,$cid){ if($null -eq $cid){ return [pscustomobject]@{ conversion_action_name=$label } }; return [pscustomobject]@{ conversion_action_id=$cid; conversion_action_name=$label } }
function PpRow($cell,$cur,$cmp){ return @{ c=$cell; cur=@($cur); cmp=@($cmp) } }
function PpObj($rows,$total,$dimName,$dimId,$dr){
  if(-not $dimName){ $dimName='Conversion action'; $dimId='google-adwords:conversion_action' }
  if($null -eq $dr){ $dr=$script:ppParent }
  $edges=@()
  foreach($r in @($rows)){ $edges += (Node (@($r.c) + @($r.cur)) (@($r.c) + @($r.cmp)) $null) }
  if($total){ $edges += (Node (@('Total') + @($total.cur)) (@('Total') + @($total.cmp)) @{ t=$true; s=$false }) }
  $metConn = FieldsConn @($script:ppMetIds | ForEach-Object { [pscustomobject]@{ id=$_; name=(($_ -split ':')[-1]) } })
  W ([pscustomobject]@{ visual=@{id='TABLE'}; displayOptions=[pscustomobject]@{title='Conversions by action'}; source=$script:ppSrc; manualKpiOptions=$null
       comparisonFormat='ABSOLUTE'; content=$null; target=$null; dims=(FieldsConn @([pscustomobject]@{ name=$dimName; id=$dimId }))
       metrics=$metConn; data=[pscustomobject]@{ edges=$edges; pageInfo=[pscustomobject]@{ hasNextPage=$false; endCursor=$null } }; dateRange=$dr })
}
function PpOutcome($outcome,$reason,[switch]$Truncated){ [pscustomobject]@{ id='p'; outcome=$outcome; reason=$reason; pagesFetched=1; endCursor=$null; truncated=[bool]$Truncated; hasNextPage=$false; waitedMs=0; queries=1 } }
function PpNorm($obj,$oc){ if($null -eq $oc){ $oc=PpOutcome 'filled' $null }; Normalize-Widget @{ id='wpp'; visual='TABLE'; section='s1' } $obj $oc 0 }
function PpNewPass { [ordered]@{ state='ran'; window=$null; widgets=@(); rowsAdded=0; widgetsWithMismatch=@(); widgetsNotChecked=@() } }
# current: A 10 (prev 20), B 5 (prev 10); total 15, compare total 130 (C's 100 is in the total and in no row)
$ppCurRows = @((PpRow (PpCell 'A' '1') @(10,0.1) @(20,0.2)), (PpRow (PpCell 'B' '2') @(5,0.05) @(10,0.1)))
$ppCurTot  = @{ cur=@(15,0.08); cmp=@(130,0.3) }
$ppPrevRows = @((PpRow (PpCell 'A' '1') @(20,0.2) @(0,0)), (PpRow (PpCell 'B' '2') @(10,0.1) @(0,0)),
                (PpRow (PpCell 'C - Directions' '3') @(100,0.5) @(0,0)), (PpRow (PpCell 'D' '4') @(0,0) @(0,0)))
$ppPrevTot = @{ cur=@(130,0.3); cmp=@(0,0) }

Write-Host "== EXTR-aPrevPass-1: Merge-PreviousPeriodRows adds previous-only rows =="
$ppW = PpNorm (PpObj $ppCurRows $ppCurTot)
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows $ppPrevTot)
$ppAdded = @($ppW.rows | Where-Object { $_.previousOnly })
Assert ($ppR.status -eq 'ok' -and $ppR.rowsAdded -eq 1) "AM1 one previous-only row added (status '$($ppR.status)' reason '$($ppR.reason)' added $($ppR.rowsAdded))"
Assert ($ppAdded.Count -eq 1 -and @($ppAdded[0].dimensions.Values)[0] -eq 'C - Directions') "AM1 the added row is the previous-only action"
$ppMv = @($ppAdded[0].metrics.Values)
Assert ($ppMv[0].current -eq 0 -and $null -ne $ppMv[0].current -and $ppMv[0].compare -eq 100) "AM2 additive metric: current 0, compare = the previous value"
Assert ($null -eq $ppMv[1].current -and $ppMv[1].compare -eq 0.5) "AM3 non-additive metric (conversion_rate): current null, compare kept"
Assert (@($ppW.rows | Where-Object { @($_.dimensions.Values)[0] -eq 'D' }).Count -eq 0) "AM4 an all-zero previous row is not added"
Assert ($ppR.rowsCompared -eq 2 -and $ppR.valueMismatches -eq 0 -and -not $ppR.totalMismatch) "AM5 shared rows audited: 2 compared, no mismatch"
Assert ($ppAdded[0].rowKey -like '3|*') "AM6 the added row's rowKey continues the widget's ordinals (got '$($ppAdded[0].rowKey)')"
$ppPass = PpNewPass; Add-PrevPassResult $ppPass $ppR
Assert ($ppPass.rowsAdded -eq 1 -and @($ppPass.widgetsNotChecked).Count -eq 0 -and @($ppPass.widgets).Count -eq 1) "AM7 an ok widget is recorded, counted, and not 'not checked'"

Write-Host "== EXTR-aPrevPass-1: value and total mismatches are counted =="
$ppPrevMis = @((PpRow (PpCell 'A' '1') @(21,0.2) @(0,0)), (PpRow (PpCell 'B' '2') @(10,0.1) @(0,0)), (PpRow (PpCell 'C - Directions' '3') @(100,0.5) @(0,0)))
$ppW = PpNorm (PpObj $ppCurRows $ppCurTot)
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevMis @{ cur=@(131,0.3); cmp=@(0,0) })
Assert ($ppR.valueMismatches -eq 1) "AX1 one shared row differs from the comparison column (got $($ppR.valueMismatches))"
Assert ($ppR.totalMismatch) "AX2 the previous total (131) differs from the comparison total (130)"
$ppPass = PpNewPass; Add-PrevPassResult $ppPass $ppR
Assert (@($ppPass.widgetsWithMismatch) -contains 'wpp') "AX3 the widget is listed in widgetsWithMismatch"

Write-Host "== EXTR-aPrevPass-1: truncated or failed current pull adds nothing =="
$ppW = PpNorm (PpObj $ppCurRows $ppCurTot) (PpOutcome 'incomplete' 'partial-pages' -Truncated)
$ppN0 = @($ppW.rows).Count
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows $ppPrevTot)
Assert ($ppR.status -eq 'incomplete' -and $ppR.reason -eq 'current-truncated' -and $ppR.rowsAdded -eq 0 -and @($ppW.rows).Count -eq $ppN0) "AC1 truncated current table: nothing added, status incomplete/current-truncated"
$ppPass = PpNewPass; Add-PrevPassResult $ppPass $ppR
Assert (@($ppPass.widgetsNotChecked) -contains 'wpp:current-truncated') "AC2 a truncated current table lands in widgetsNotChecked"
foreach($ppOc in @(@('incomplete','budget-exhausted'),@('incomplete','run-budget-exhausted'),@('rejected',$null))){
  $ppW = PpNorm (PpObj $ppCurRows $ppCurTot) (PpOutcome $ppOc[0] $ppOc[1])
  $ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows $ppPrevTot)
  Assert ($ppR.status -eq 'incomplete' -and $ppR.reason -eq 'current-incomplete' -and $ppR.rowsAdded -eq 0) "AC3 current fetch '$($ppOc[0])' => nothing added, current-incomplete"
}
$ppW = PpNorm (PpObj $ppCurRows $ppCurTot) (PpOutcome 'empty-resolved' $null)
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows $ppPrevTot)
Assert ($ppR.status -eq 'ok') "AC4 an empty-resolved current fetch is a complete current table"

Write-Host "== EXTR-aPrevPass-1: non-exhaustive (top-N) tables add nothing =="
# current rows 15 but total 40: the widget shows a cut, so C may simply sit below it
$ppW = PpNorm (PpObj $ppCurRows @{ cur=@(40,0.08); cmp=@(130,0.3) })
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows $ppPrevTot)
Assert ($ppR.status -eq 'non-exhaustive' -and $ppR.reason -eq 'current-rows-not-total' -and $ppR.rowsAdded -eq 0) "AN1 current rows do not sum to the current total => nothing added ($($ppR.status)/$($ppR.reason))"
Assert ($ppR.rowsCompared -eq 2) "AN1 the shared-row audit still runs on a non-exhaustive table"
$ppPass = PpNewPass; Add-PrevPassResult $ppPass $ppR
Assert (@($ppPass.widgetsNotChecked) -contains 'wpp:non-exhaustive/current-rows-not-total') "AN2 a non-exhaustive widget counts toward widgetsNotChecked"
$ppW = PpNorm (PpObj $ppCurRows $ppCurTot)
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows @{ cur=@(400,0.3); cmp=@(0,0) })
Assert ($ppR.status -eq 'non-exhaustive' -and $ppR.reason -eq 'previous-rows-not-total' -and $ppR.rowsAdded -eq 0) "AN3 previous rows do not sum to the previous total => nothing added"
$ppW = PpNorm (PpObj $ppCurRows @{ cur=@(15,0.08); cmp=@(60,0.3) })
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows $ppPrevTot)
Assert ($ppR.status -eq 'non-exhaustive' -and $ppR.reason -eq 'compare-exceeds-total' -and $ppR.rowsAdded -eq 0) "AN4 merged comparison rows would exceed the comparison total => nothing added"
$ppW = PpNorm (PpObj $ppCurRows $null)
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows $ppPrevTot)
Assert ($ppR.status -eq 'non-exhaustive' -and $ppR.reason -eq 'current-no-total' -and $ppR.rowsAdded -eq 0) "AN5 no current total row => cannot prove exhaustive, nothing added"
$ppW = PpNorm (PpObj $ppCurRows @{ cur=@(15.004,0.08); cmp=@(130,0.3) })
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows $ppPrevTot)
Assert ($ppR.status -eq 'ok' -and $ppR.rowsAdded -eq 1) "AN6 a display-rounding difference is tolerated"

Write-Host "== EXTR-aPrevPass-1: merge keys (cell id, else label; duplicates are ambiguous) =="
# a renamed action (same id) is the SAME row, not previous-only
$ppPrevRen = @((PpRow (PpCell 'A (old name)' '1') @(20,0.2) @(0,0)), (PpRow (PpCell 'B' '2') @(10,0.1) @(0,0)), (PpRow (PpCell 'C - Directions' '3') @(100,0.5) @(0,0)))
$ppW = PpNorm (PpObj $ppCurRows $ppCurTot)
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRen $ppPrevTot)
Assert ($ppR.rowsCompared -eq 2 -and $ppR.rowsAdded -eq 1) "AK1 keyed on the cell id: a renamed row matches, only C is added"
# without ids, 'A|B' and 'A/B' are different labels and must not collide
$ppCurL = @((PpRow (PpCell 'A|B' $null) @(10,0.1) @(20,0.2)), (PpRow (PpCell 'A/B' $null) @(5,0.05) @(10,0.1)))
$ppPrevL = @((PpRow (PpCell 'A|B' $null) @(20,0.2) @(0,0)), (PpRow (PpCell 'A/B' $null) @(10,0.1) @(0,0)), (PpRow (PpCell 'C' $null) @(100,0.5) @(0,0)))
$ppW = PpNorm (PpObj $ppCurL $ppCurTot)
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevL $ppPrevTot)
Assert ($ppR.status -eq 'ok' -and $ppR.rowsCompared -eq 2 -and $ppR.rowsAdded -eq 1) "AK2 'A|B' and 'A/B' stay distinct keys ($($ppR.status)/$($ppR.reason))"
# a duplicate label (no ids) on the current side: every match is a guess -> no audit, no adds
$ppCurD = @((PpRow (PpCell 'Same' $null) @(10,0.1) @(20,0.2)), (PpRow (PpCell 'Same' $null) @(5,0.05) @(10,0.1)))
$ppPrevD = @((PpRow (PpCell 'Same' $null) @(99,0.2) @(0,0)), (PpRow (PpCell 'C' $null) @(100,0.5) @(0,0)))
$ppW = PpNorm (PpObj $ppCurD $ppCurTot); $ppN0 = @($ppW.rows).Count
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevD @{ cur=@(199,0.3); cmp=@(0,0) })
Assert ($ppR.status -eq 'ambiguous-keys' -and $ppR.rowsAdded -eq 0 -and $ppR.rowsCompared -eq 0 -and $ppR.valueMismatches -eq 0 -and -not $ppR.totalMismatch -and @($ppW.rows).Count -eq $ppN0) "AK3 duplicate current keys => ambiguous-keys, audit and adds both skipped"
# duplicate on the previous side only (same id twice)
$ppPrevD2 = @((PpRow (PpCell 'A' '1') @(20,0.2) @(0,0)), (PpRow (PpCell 'A again' '1') @(10,0.1) @(0,0)), (PpRow (PpCell 'C' '3') @(100,0.5) @(0,0)))
$ppW = PpNorm (PpObj $ppCurRows $ppCurTot)
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevD2 $ppPrevTot)
Assert ($ppR.status -eq 'ambiguous-keys' -and $ppR.rowsAdded -eq 0) "AK4 duplicate previous keys => ambiguous-keys"
$ppPass = PpNewPass; Add-PrevPassResult $ppPass $ppR
Assert (@($ppPass.widgetsNotChecked) -contains 'wpp:ambiguous-keys') "AK5 an ambiguous widget counts toward widgetsNotChecked"
# two DIFFERENT actions sharing a label but not an id are two rows
$ppCurS = @((PpRow (PpCell 'Calls' '7') @(10,0.1) @(20,0.2)), (PpRow (PpCell 'Calls' '8') @(5,0.05) @(10,0.1)))
$ppPrevS = @((PpRow (PpCell 'Calls' '7') @(20,0.2) @(0,0)), (PpRow (PpCell 'Calls' '8') @(10,0.1) @(0,0)), (PpRow (PpCell 'C' '3') @(100,0.5) @(0,0)))
$ppW = PpNorm (PpObj $ppCurS $ppCurTot)
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevS $ppPrevTot)
Assert ($ppR.status -eq 'ok' -and $ppR.rowsCompared -eq 2 -and $ppR.rowsAdded -eq 1) "AK6 same label, different ids => distinct keys, not ambiguous"
Assert ((Get-PrevPassCellKey (PpCell 'X' '5') $true) -ne (Get-PrevPassCellKey 'id:conversion_action_id=5' $true)) "AK7 an id key can never equal a label key"

Write-Host "== EXTR-aMatchedShape-1: two-dimension tables keyed alike on both sides =="
# Location / Campaign name, two metrics. Cells carry distinct id and name properties per position.
function P2L($name,$lid){ if($null -eq $lid){ return [pscustomobject]@{ location_name=$name } }; return [pscustomobject]@{ location_id=$lid; location_name=$name } }
function P2C($name,$cid){ if($null -eq $cid){ return [pscustomobject]@{ campaign_name=$name } }; return [pscustomobject]@{ campaign_id=$cid; campaign_name=$name } }
function P2Row($l,$c,$cur,$cmp){ return @{ c=@($l,$c); cur=@($cur); cmp=$cmp } }
$p2Dims = @([pscustomobject]@{ name='Location'; id='google-adwords:location' }, [pscustomobject]@{ name='Campaign name'; id='google-adwords:campaign_name' })
function P2Obj($rows,$total,$p2d){
  if($null -eq $p2d){ $p2d=$script:p2Dims }
  $edges=@()
  foreach($r in @($rows)){
    $cmpCells=$null; if($null -ne $r.cmp){ $cmpCells=(@($r.c) + @($r.cmp)) }
    $edges += (Node (@($r.c) + @($r.cur)) $cmpCells $null)
  }
  if($total){
    $tc=$null; if($null -ne $total.cmp){ $tc=(@('Total','') + @($total.cmp)) }
    $edges += (Node (@('Total','') + @($total.cur)) $tc @{ t=$true; s=$false })
  }
  $metConn = FieldsConn @($script:ppMetIds | ForEach-Object { [pscustomobject]@{ id=$_; name=(($_ -split ':')[-1]) } })
  W ([pscustomobject]@{ visual=@{id='TABLE'}; displayOptions=[pscustomobject]@{title='Location by campaign'}; source=$script:ppSrc; manualKpiOptions=$null
       comparisonFormat='ABSOLUTE'; content=$null; target=$null; dims=(FieldsConn @($p2d))
       metrics=$metConn; data=[pscustomobject]@{ edges=$edges; pageInfo=[pscustomobject]@{ hasNextPage=$false; endCursor=$null } }; dateRange=$script:ppParent })
}
$p2Grp = [pscustomobject]@{ campaigns=@('auto loans','visa traditional') }   # DimName -> '(group)'
# THE INCIDENT (QCU November 2026): no comparison column on the current table; October's campaign
# cell is a grouped cell; the previous rows sum to their total, so every older check passed.
$p2Cur = @((P2Row (P2L 'Massachusetts' '1') (P2C 'Visa' '10') @(10,0.1) $null), (P2Row (P2L 'Norfolk' '2') (P2C 'Visa' '10') @(5,0.05) $null))
$p2CurTot = @{ cur=@(15,0.08); cmp=$null }
$p2PrevTot = @{ cur=@(30,0.3); cmp=$null }
foreach($p2Blank in @(@('grouped',$p2Grp), @('null',$null), @('empty',''), @('whitespace','  '), @('placeholder id',[pscustomobject]@{ campaign_id=0; campaign_name=$null }))){
  $p2Prev = @((P2Row (P2L 'Massachusetts' '1') $p2Blank[1] @(20,0.2) $null), (P2Row (P2L 'Norfolk' '2') $p2Blank[1] @(10,0.1) $null))
  $ppW = PpNorm (P2Obj $p2Cur $p2CurTot); $ppN0 = @($ppW.rows).Count
  $ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2Prev $p2PrevTot)
  Assert ($ppR.status -eq 'incomplete' -and $ppR.reason -eq 'key-shape-mismatch' -and $ppR.rowsAdded -eq 0 -and @($ppW.rows).Count -eq $ppN0) "MS1 previous campaign cell '$($p2Blank[0])' on every row => key-shape-mismatch, nothing added ($($ppR.status)/$($ppR.reason), added $($ppR.rowsAdded))"
}
$ppPass = PpNewPass; Add-PrevPassResult $ppPass $ppR
Assert (@($ppPass.widgetsNotChecked) -contains 'wpp:key-shape-mismatch') "MS2 the mis-keyed table lands in widgetsNotChecked"
# the reverse direction: the CURRENT side names nothing at a position the previous side names
$p2CurG = @((P2Row (P2L 'Massachusetts' '1') $p2Grp @(10,0.1) $null), (P2Row (P2L 'Norfolk' '2') $p2Grp @(5,0.05) $null))
$p2PrevN = @((P2Row (P2L 'Massachusetts' '1') (P2C 'Visa' '10') @(20,0.2) $null), (P2Row (P2L 'Norfolk' '2') (P2C 'Visa' '10') @(10,0.1) $null))
$ppW = PpNorm (P2Obj $p2CurG $p2CurTot)
$ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2PrevN $p2PrevTot)
Assert ($ppR.reason -eq 'key-shape-mismatch' -and $ppR.rowsAdded -eq 0) "MS3 current side blank, previous side named => key-shape-mismatch ($($ppR.reason))"
# a mixed previous pull (one grouped row among named ones): the grouped row cannot be called previous-only
$p2PrevMix = @((P2Row (P2L 'Massachusetts' '1') (P2C 'Visa' '10') @(10,0.1) $null), (P2Row (P2L 'Norfolk' '2') $p2Grp @(20,0.2) $null))
$ppW = PpNorm (P2Obj $p2Cur $p2CurTot)
$ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2PrevMix $p2PrevTot)
Assert ($ppR.reason -eq 'key-shape-mismatch' -and $ppR.rowsAdded -eq 0) "MS4 an unmatched previous row that names nothing at a position is never added ($($ppR.reason))"
# a position blank on EVERY row of both sides (QCU 'Campaign / Bidding strategy status': the status is
# empty in both months) is no mis-key: the ended campaign is still added
$p2CurBs = @((P2Row (P2C 'Visa' '10') '' @(10,0.1) @(20,0.2)))
$p2PrevBs = @((P2Row (P2C 'Visa' '10') '' @(20,0.2) $null), (P2Row (P2C 'Auto' '11') '' @(100,0.5) $null))
$p2DimsBs = @([pscustomobject]@{ name='Campaign'; id='google-adwords:campaign' }, [pscustomobject]@{ name='Bidding strategy status'; id='google-adwords:bidding_strategy_status' })
$ppW = PpNorm (P2Obj $p2CurBs @{ cur=@(10,0.1); cmp=@(120,0.3) } $p2DimsBs)
$ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2PrevBs @{ cur=@(120,0.3); cmp=$null } $p2DimsBs)
Assert ($ppR.status -eq 'ok' -and $ppR.rowsAdded -eq 1 -and $ppR.rowsCompared -eq 1) "MS20 a dimension blank on every row of both sides does not block a real ended row ($($ppR.status)/$($ppR.reason))"
# genuine ended rows in a two-dimension table are still found - with a comparison column ...
$p2CurC = @((P2Row (P2L 'Massachusetts' '1') (P2C 'Visa' '10') @(10,0.1) @(20,0.2)))
$p2PrevE = @((P2Row (P2L 'Massachusetts' '1') (P2C 'Visa' '10') @(20,0.2) $null), (P2Row (P2L 'Massachusetts' '1') (P2C 'Auto' '11') @(100,0.5) $null))
$ppW = PpNorm (P2Obj $p2CurC @{ cur=@(10,0.1); cmp=@(120,0.3) })
$ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2PrevE @{ cur=@(120,0.3); cmp=$null })
$ppAdded = @($ppW.rows | Where-Object { $_.previousOnly })
Assert ($ppR.status -eq 'ok' -and $ppR.rowsAdded -eq 1 -and $ppR.rowsCompared -eq 1 -and @($ppAdded[0].dimensions.Values)[1] -eq 'Auto') "MS5 a campaign that ended is still added in a two-dimension table ($($ppR.status)/$($ppR.reason), added $($ppR.rowsAdded))"
# ... and without one, when other rows matched
$ppW = PpNorm (P2Obj @((P2Row (P2L 'Massachusetts' '1') (P2C 'Visa' '10') @(10,0.1) $null)) @{ cur=@(10,0.1); cmp=$null })
$ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2PrevE @{ cur=@(120,0.3); cmp=$null })
Assert ($ppR.status -eq 'ok' -and $ppR.rowsAdded -eq 1 -and $ppR.rowsCompared -eq 1) "MS6 no comparison column but rows matched => the ended row is added ($($ppR.status)/$($ppR.reason))"
# no comparison column and no row matched: not checked, never guessed
$p2PrevNone = @((P2Row (P2L 'Norfolk' '2') (P2C 'Auto' '11') @(100,0.5) $null))
$ppW = PpNorm (P2Obj @((P2Row (P2L 'Massachusetts' '1') (P2C 'Visa' '10') @(10,0.1) $null)) @{ cur=@(10,0.1); cmp=$null })
$ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2PrevNone @{ cur=@(100,0.5); cmp=$null })
Assert ($ppR.status -eq 'incomplete' -and $ppR.reason -eq 'no-shared-rows' -and $ppR.rowsAdded -eq 0) "MS7 no comparison column and no shared row => no-shared-rows ($($ppR.status)/$($ppR.reason))"
# a current row WITH a previous value that the previous pull does not contain: the keys disagree
$p2CurL = @((P2Row (P2L 'Massachusetts' $null) (P2C 'Visa' $null) @(10,0.1) @(20,0.2)))
$p2PrevRen = @((P2Row (P2L 'Massachusetts' $null) (P2C 'Visa (renamed)' $null) @(20,0.2) $null), (P2Row (P2L 'Massachusetts' $null) (P2C 'Auto' $null) @(100,0.5) $null))
$ppW = PpNorm (P2Obj $p2CurL @{ cur=@(10,0.1); cmp=@(120,0.3) })
$ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2PrevRen @{ cur=@(120,0.3); cmp=$null })
Assert ($ppR.reason -eq 'key-shape-mismatch' -and $ppR.rowsAdded -eq 0) "MS8 a current row's previous value missing from the previous pull => key-shape-mismatch ($($ppR.reason))"
# the previous pull must break down by the same dimensions, in the same order
$ppW = PpNorm (P2Obj $p2CurC @{ cur=@(10,0.1); cmp=@(120,0.3) })
$ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2PrevE @{ cur=@(120,0.3); cmp=$null } @($p2Dims[1], $p2Dims[0]))
Assert ($ppR.reason -eq 'dimension-mismatch' -and $ppR.rowsAdded -eq 0) "MS9 swapped dimension order => dimension-mismatch ($($ppR.reason))"
$ppR = Merge-PreviousPeriodRows (PpNorm (P2Obj $p2CurC @{ cur=@(10,0.1); cmp=@(120,0.3) })) (P2Obj $p2PrevE @{ cur=@(120,0.3); cmp=$null } @($p2Dims[0], [pscustomobject]@{ name='Campaign name'; id='google-adwords:campaign_id' }))
Assert ($ppR.reason -eq 'dimension-mismatch') "MS10 same names, different dimension id => dimension-mismatch ($($ppR.reason))"
# one cell short: the metrics would shift left
$p2Short = @(@{ c=@((P2L 'Massachusetts' '1')); cur=@(20,0.2); cmp=$null }, @{ c=@((P2L 'Norfolk' '2')); cur=@(100,0.5); cmp=$null })
$ppR = Merge-PreviousPeriodRows (PpNorm (P2Obj $p2CurC @{ cur=@(10,0.1); cmp=@(120,0.3) })) (P2Obj $p2Short @{ cur=@(120,0.3); cmp=$null })
Assert ($ppR.reason -eq 'cell-count-mismatch' -and $ppR.rowsAdded -eq 0) "MS11 a previous row one cell short => cell-count-mismatch ($($ppR.reason))"
# ids at position 0 on both sides, at position 1 only on the current side: id at 0, label at 1
$p2PrevMixId = @((P2Row (P2L 'MA (renamed)' '1') (P2C 'Visa' $null) @(20,0.2) $null), (P2Row (P2L 'MA (renamed)' '1') (P2C 'Auto' $null) @(100,0.5) $null))
$ppW = PpNorm (P2Obj $p2CurC @{ cur=@(10,0.1); cmp=@(120,0.3) })
$ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2PrevMixId @{ cur=@(120,0.3); cmp=$null })
Assert ($ppR.status -eq 'ok' -and $ppR.rowsCompared -eq 1 -and $ppR.rowsAdded -eq 1) "MS12 id basis per position: matched by id at 0 and label at 1, one ended row added ($($ppR.status)/$($ppR.reason))"
$p2Basis = Get-PrevPassIdBasis @(,@((P2L 'A' '1'), (P2C 'V' '10'))) @(,@((P2L 'A' '1'), (P2C 'V' $null))) 2 $true
Assert (@($p2Basis).Count -eq 2 -and $p2Basis[0] -eq $true -and $p2Basis[1] -eq $false) "MS13 Get-PrevPassIdBasis returns one bool per position (got $(@($p2Basis) -join ','))"
# the same entity with a different set of id properties matches by label rather than never
$p2PrevXid = @((P2Row (P2L 'Massachusetts' '1') ([pscustomobject]@{ campaign_id='10'; customer_id='5'; campaign_name='Visa' }) @(20,0.2) $null), (P2Row (P2L 'Massachusetts' '1') ([pscustomobject]@{ campaign_id='11'; customer_id='5'; campaign_name='Auto' }) @(100,0.5) $null))
$ppR = Merge-PreviousPeriodRows (PpNorm (P2Obj $p2CurC @{ cur=@(10,0.1); cmp=@(120,0.3) })) (P2Obj $p2PrevXid @{ cur=@(120,0.3); cmp=$null })
Assert ($ppR.status -eq 'ok' -and $ppR.rowsCompared -eq 1 -and $ppR.rowsAdded -eq 1) "MS14 different id-property sets fall back to labels and still match ($($ppR.status)/$($ppR.reason))"
# a literal '(not set)' is a name, not a blank: the table is checked as usual
$p2CurNs = @((P2Row (P2L 'Massachusetts' '1') '(not set)' @(10,0.1) @(20,0.2)))
$p2PrevNs = @((P2Row (P2L 'Massachusetts' '1') '(not set)' @(20,0.2) $null), (P2Row (P2L 'Norfolk' '2') '(not set)' @(100,0.5) $null))
$ppR = Merge-PreviousPeriodRows (PpNorm (P2Obj $p2CurNs @{ cur=@(10,0.1); cmp=@(120,0.3) })) (P2Obj $p2PrevNs @{ cur=@(120,0.3); cmp=$null })
Assert ($ppR.status -eq 'ok' -and $ppR.rowsAdded -eq 1) "MS15 '(not set)' across a position is not refused ($($ppR.status)/$($ppR.reason))"
# ACCEPTED false refusal, pinned: every previous row blank at a position the current side names
# (e.g. Campaign / Ad group where October was all Performance Max) is not checked, though real.
$p2PrevPm = @((P2Row (P2L 'Massachusetts' '1') $null @(120,0.3) $null))
$ppR = Merge-PreviousPeriodRows (PpNorm (P2Obj $p2CurC @{ cur=@(10,0.1); cmp=@(120,0.3) })) (P2Obj $p2PrevPm @{ cur=@(120,0.3); cmp=$null })
Assert ($ppR.reason -eq 'key-shape-mismatch' -and $ppR.rowsAdded -eq 0) "MS16 accepted false refusal pinned: an all-blank previous position is not checked"
# an empty current table (every row ended): the shape guards do not apply, the rows are added
$ppW = PpNorm (P2Obj @() @{ cur=@(0,0); cmp=@(30,0.3) }) (PpOutcome 'empty-resolved' $null)
$ppR = Merge-PreviousPeriodRows $ppW (P2Obj $p2PrevN $p2PrevTot)
Assert ($ppR.status -eq 'ok' -and $ppR.rowsAdded -eq 2) "MS17 an empty current table still takes every ended row ($($ppR.status)/$($ppR.reason), added $($ppR.rowsAdded))"
# the per-position basis accepts a scalar (broadcast) or one entry per position, nothing else
$p2Cells = @((P2L 'A' '1'), (P2C 'V' '10'))
Assert ((Get-PrevPassRowKey $p2Cells 2 $true) -eq (Get-PrevPassRowKey $p2Cells 2 @($true,$true))) "MS18 a scalar id basis is broadcast to every position"
Assert ((Get-PrevPassRowKey $p2Cells 2 @($true,$false)) -ne (Get-PrevPassRowKey $p2Cells 2 $true)) "MS18 a per-position basis keys position 1 by label"
$p2Threw=$false; try { [void](Get-PrevPassRowKey $p2Cells 2 @($true,$true,$true)) } catch { $p2Threw=$true }
Assert $p2Threw "MS18 an id basis of the wrong length throws"
Assert ((Test-PrevPassBlankCell $p2Grp) -and (Test-PrevPassBlankCell '(group)') -and (Test-PrevPassBlankCell $null) -and -not (Test-PrevPassBlankCell '(not set)') -and -not (Test-PrevPassBlankCell (P2C 'Visa' '10'))) "MS19 blank = no label, whitespace or '(group)', judged alike raw and normalized"

Write-Host "== EXTR-aPrevPass-1: own date range and time dimensions are skipped =="
$ppOwn = [pscustomobject]@{ primary=[pscustomobject]@{ type='STATIC'; start='2026-01-01'; end='2026-11-30' } }
$ppW = PpNorm (PpObj $ppCurRows $ppCurTot $null $null $ppOwn)
Assert ($ppW.dateRangeInherited -eq $false) "AS0 fixture: the widget's own range normalizes to dateRangeInherited=false"
$ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows $ppPrevTot)
Assert ($ppR.status -eq 'skipped' -and $ppR.reason -eq 'own-date-range' -and $ppR.rowsAdded -eq 0) "AS1 own date range => skipped, own-date-range"
$ppPass = PpNewPass; Add-PrevPassResult $ppPass $ppR
Assert (@($ppPass.widgets).Count -eq 1 -and @($ppPass.widgetsNotChecked).Count -eq 0) "AS2 own-date-range is recorded but is not a gap in this check"
foreach($ppTd in @('Quarter','Year','Month')){
  $ppW = PpNorm (PpObj $ppCurRows $ppCurTot $ppTd ('google-adwords:' + $ppTd.ToLower()))
  $ppR = Merge-PreviousPeriodRows $ppW (PpObj $ppPrevRows $ppPrevTot $ppTd ('google-adwords:' + $ppTd.ToLower()))
  Assert ($ppR.reason -eq 'time-dimension' -and $ppR.rowsAdded -eq 0) "AS3 '$ppTd' breakdown => time-dimension, nothing added"
  $ppPass = PpNewPass; Add-PrevPassResult $ppPass $ppR
  Assert (@($ppPass.widgets).Count -eq 0 -and @($ppPass.widgetsNotChecked).Count -eq 0) "AS4 a '$ppTd' skip is silent"
}

Write-Host "== EXTR-aPrevPass-1: Get-PrevPassPreSkip decides before the fetch =="
Assert ($null -eq (Get-PrevPassPreSkip (PpObj $ppCurRows $ppCurTot) (PpOutcome 'filled' $null) 'w1')) "AP-1 a whole, inherited, non-time breakdown is re-read"
Assert ((Get-PrevPassPreSkip (PpObj $ppCurRows $ppCurTot 'Quarter' 'google-adwords:quarter') (PpOutcome 'filled' $null) 'w1').reason -eq 'time-dimension') "AP-2 a Quarter breakdown is skipped before the fetch"
Assert ((Get-PrevPassPreSkip (PpObj $ppCurRows $ppCurTot $null $null $ppOwn) (PpOutcome 'filled' $null) 'w1').reason -eq 'own-date-range') "AP-3 own date range is skipped before the fetch"
$ppPs = Get-PrevPassPreSkip (PpObj $ppCurRows $ppCurTot) (PpOutcome 'incomplete' 'partial-pages' -Truncated) 'w1'
Assert ($ppPs.status -eq 'incomplete' -and $ppPs.reason -eq 'current-truncated') "AP-4 a truncated current pull is not re-read and is reported"
$ppPs = Get-PrevPassPreSkip (PpObj $ppCurRows $ppCurTot) (PpOutcome 'incomplete' 'budget-exhausted') 'w1'
Assert ($ppPs.status -eq 'incomplete' -and $ppPs.reason -eq 'current-incomplete') "AP-5 a failed current pull is not re-read and is reported"
$ppKpi = W ([pscustomobject]@{ dims=(FieldsConn @()); data=[pscustomobject]@{ edges=@() } })
Assert ((Get-PrevPassPreSkip $ppKpi (PpOutcome 'filled' $null) 'w1').reason -eq 'no-dimensions') "AP-6 a widget with no breakdown is skipped"
$ppSrcPP = Get-Content (Join-Path $PSScriptRoot '..\skill\scripts\Get-SwydoReport.ps1') -Raw
$ppLoop = [regex]::Match($ppSrcPP, 'previous-period pass: [\s\S]*?no-compare-spec').Value
Assert ($ppLoop -match 'Get-PrevPassPreSkip \$fetched\[\$[w]\.id\] \$curRec\[[^\r\n]*\r?\n\s*if\(\$pskip\)\{[\s\S]*?continue[\s\S]*?Fetch-Widget \$[w] \$ppDr') "AP-7 source shape: the pass fetches only after Get-PrevPassPreSkip let the widget through"
Assert (([regex]::Matches($ppLoop, 'Fetch-Widget')).Count -eq 1) "AP-8 source shape: the pass has exactly one fetch site"

Write-Host "== EXTR-aPrevPass-1: -Period (Resolve-PeriodPin) =="
$ppNow = New-Object DateTime(2026,12,8)
Assert ($null -eq (Resolve-PeriodPin '' $ppNow) -and $null -eq (Resolve-PeriodPin $null $ppNow)) "AQ1 no -Period => no pin"
$ppPin = Resolve-PeriodPin '2026-11' $ppNow
Assert ($ppPin.period -eq '2026-11' -and $ppPin.start -eq '2026-11-01' -and $ppPin.end -eq '2026-11-30') "AQ2 2026-11 => 2026-11-01..2026-11-30"
Assert ((Resolve-PeriodPin '2024-02' $ppNow).end -eq '2024-02-29') "AQ3 leap February ends on the 29th"
Assert ((Resolve-PeriodPin '2026-11' (New-Object DateTime(2026,12,1))).start -eq '2026-11-01') "AQ4 the month just ended is accepted on the 1st"
foreach($ppBad in @('2026-13','2026-1','garbage','2026-00','26-11','2026-11-01',' 2026/11')){
  $ppMsg=$null; try { [void](Resolve-PeriodPin $ppBad $ppNow) } catch { $ppMsg=[string]$_.Exception.Message }
  Assert ($ppMsg -match 'YYYY-MM') "AQ5 malformed '$ppBad' is rejected (got '$ppMsg')"
}
foreach($ppFut in @('2026-12','2027-01')){
  $ppMsg=$null; try { [void](Resolve-PeriodPin $ppFut $ppNow) } catch { $ppMsg=[string]$_.Exception.Message }
  Assert ($ppMsg -match 'not a complete month') "AQ6 current/future '$ppFut' is rejected (got '$ppMsg')"
}
$ppSaved = [pscustomobject]@{ primary=[pscustomobject]@{ count=-1; measure='month'; type='RELATIVE' }; timeZone='Europe/Bucharest' }
$ppDr = New-PinnedDateRange $ppPin $ppSaved
Assert ($ppDr.primary.type -eq 'STATIC' -and $ppDr.primary.start -eq '2026-11-01' -and $ppDr.primary.end -eq '2026-11-30' -and $ppDr.timeZone -eq 'Europe/Bucharest') "AQ7 the pinned range is a STATIC month that keeps the saved time zone"
$ppRes = Resolve-ReportPeriod $ppDr $ppNow
Assert ($ppRes.rule -eq 'static' -and $ppRes.primary.startDate -eq '2026-11-01' -and $ppRes.primary.calendarAligned) "AQ8 the pinned range resolves as a calendar-aligned static month"
$ppIdxDef  = $ppSrcPP.IndexOf('if($DefineOnly){ return }')
$ppIdxPin  = $ppSrcPP.IndexOf('Resolve-PeriodPin ' + [char]36 + 'Period')
$ppIdxNet  = $ppSrcPP.IndexOf('Invoke-RestMethod -Uri $ShareUrl')
$ppIdxFn   = $ppSrcPP.IndexOf('function Resolve-PeriodPin')
Assert ($ppIdxFn -ge 0 -and $ppIdxFn -lt $ppIdxDef) "AQ9 Resolve-PeriodPin is defined above the -DefineOnly return"
Assert ($ppIdxPin -gt $ppIdxDef -and $ppIdxPin -lt $ppIdxNet) "AQ10 -Period is validated before the first network call"
Assert ($ppSrcPP -match '\$doc\.meta\.periodPinned\s*=' -and $ppSrcPP -match '\$doc\.meta\.savedDateRange\s*=\s*\$savedDateRange') "AQ11 meta carries periodPinned and the dashboard's saved range"
Assert (-not ($ppSrcPP -match 'NotePropertyName savedDateRange')) "AQ12 the saved range is no longer parked on an unwritten object"

Write-Host ""
Write-Host ("RESULT: {0} passed, {1} failed" -f $pass, $fail) -ForegroundColor $(if($fail){'Red'}else{'Green'})
if($fail){ exit 1 }
