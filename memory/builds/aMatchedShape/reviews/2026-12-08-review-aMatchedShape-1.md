# aMatchedShape review 1 — adversarial spec review before building

**Status:** CLOSED · rev-1 · 2026-12-08 · node a · Tier-2 · base e23e8eb6

## 1. What ran

One fresh-context reviewer read spec rev-1 against `Get-SwydoReport.ps1` (`DimName`,
`Normalize-Widget`, the previous pass) and the existing previous-pass fixtures. It ran PowerShell 5.1
snippets to check its claims and opened no extraction. Findings: 4 blockers, 6 should-fix, 3 nits.

## 2. Result

| Finding | Verdict | Where folded |
|---|---|---|
| S2 refuses an empty side, the case the pass exists for | fixed | S2 runs only when both sides have rows; MS17 |
| S1 and S2 miss reordered dimensions, other dimension ids, id-set drift, placeholder ids | fixed | S5, S1 id-name sets, S3 label-only blank; MS9, MS10, MS14, MS1 |
| No key cross-check when the current table has no comparison column | fixed | S7 and S8; MS7, MS8 |
| A bool-array parameter breaks in 5.1 (scalar binding, truthy arrays) | fixed | `$idBasis` broadcast or per position, length-checked; MS18 |
| The incident fixture must reproduce no comparison column and fail on base | fixed | MS1 to MS4, run on base `e23e8eb6`: both rows added there |
| The diagnosis mixed the incident with the asymmetric-id bug | fixed | §1 pins a grouped cell from the facts' `rowKey`; S1 called latent |
| Blank judged differently raw and normalized | fixed | S3 |
| One cell short shifts the metrics | fixed | S6; MS11 |
| Per-position fallback hazards (renames, name collisions) | accepted | S1 demotes only on unequal id-name sets; a name collision becomes `ambiguous-keys`, safe |
| S2 also refuses some real tables | accepted, pinned | §3 non-goal; MS16 |
| Missing fixtures | fixed | MS1 to MS20 |
| Downstream reason allowlist | checked | none exists; reasons pass through |
| Previous fetch ignores `hasNextPage` | deferred | §3 follow-up |

Found after building, by the live run: S4 as specified refused the real Auto Loans row, because
'Bidding strategy status' is empty on every row in both months. S4 now counts only positions the
current side names (MS20), and the measurement was repeated.

## 3. Measured cost

One reviewer, about 120 k subagent tokens; two live pulls of the QCU report for the flip set.
