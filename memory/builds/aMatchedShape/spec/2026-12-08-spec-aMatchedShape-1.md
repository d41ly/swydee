# EXTR-aMatchedShape-1 — previous-period rows must be keyed the same way on both sides

**Status:** CLOSED · rev-2 · 2026-12-08 · node a · Tier-2 · base e23e8eb6 · streams extraction · review 2026-12-08-review-aMatchedShape-1 · landed 6b92ab6

## 1. Goal

The previous-period pass (EXTR-aPrevPass-1) raised four false major `ANOM_PREVIOUS_ONLY` findings
on the live Quincy Credit Union November 2026 report. They covered every October row of the
"Location / Campaign name" table: Massachusetts, Norfolk County, Plymouth County and Dorchester.
The facts pin the mechanism without the raw pull. The added rows' `rowKey` reads
`<location>|(group)`, while every current row reads `<location>|<campaign>`. October ran two
campaigns, so Swydo returned a grouped campaign cell, which `DimName` renders as `(group)`. November
ran one, so its cell names it. No October row could match its November row. The table has no
comparison column, so the shared-row audit and `compare-exceeds-total` had nothing to check, and the
October rows summed to their own total. The pass must never call a row previous-only because the two
pulls shaped their keys differently.

## 2. Scope (IN)

- S1: choose the key basis per dimension position (`Get-PrevPassIdBasis`). A position keys by cell id
  only when the current raw cells align with the rows and every named cell at that position, on BOTH
  sides, carries the same non-empty set of id property names. Otherwise both sides key it by label.
  Before, the basis was one table-wide flag taken from the current side, so a previous cell without
  ids got a `label:` key that could never equal a current `id:` key. This is a latent bug, not the
  incident's cause.
- S2: when both sides have data rows and a position is blank on every row of one side but named on
  some row of the other, the widget is not checked (`key-shape-mismatch`).
- S3: a blank cell is `$null`, or a cell whose label (`DimName`, or the string itself) is empty,
  whitespace or `(group)`. Judged on the label alone, the same way for a raw cell and a normalized
  string, so an id cannot hide a blank label. A blank cell keys as `blank:` on both sides.
- S4: a previous-only candidate that is blank at a position the current side names is never added
  (`key-shape-mismatch`). A position blank on every current row keys alike and does not count.
- S5: the previous pull must break down by the same dimensions in the same order: ids compared where
  both carry one, else names (`dimension-mismatch`).
- S6: every previous data and total row must carry one cell per dimension and per metric
  (`cell-count-mismatch`).
- S7: a current row with a non-zero previous value that has no partner in the previous pull means the
  keys disagree (`key-shape-mismatch`).
- S8: with no comparison column on the current table, a table where no row matched at all is not
  checked (`no-shared-rows`).
- S9: regression tests in `tests/Test-Extractor.ps1` (MS1 to MS20), each run first against base
  `e23e8eb6`.
- S10: a measured flip set on the live QCU November 2026 report, base and fixed pulls back to back.

S4, S7 and S8 run only when the table has candidates, so a table with nothing to add is never
refused by them. Every refusal lands in `meta.previousPass.widgetsNotChecked`, which the run already
turns into the client-safe "previous-period check incomplete" warning.

## 3. Non-goals (OUT)

- No fuzzy matching. A row is never matched on a subset of its dimensions.
- No change to the analyzer, the closer, the facts shape or `meta.factsVersion`.
- Accepted false refusal, pinned by MS16: a position blank on every previous row and named on the
  current side (for example "Campaign / Ad group" where October was all Performance Max) is not
  checked, though its ended rows are real.
- Follow-up, not built: the previous fetch checks `truncated` but not `hasNextPage`, unlike the
  current side. A partial previous pull mostly fails the sum checks already.

## 4. Design

### Data model

No new field. `reason` gains `key-shape-mismatch`, `dimension-mismatch` (now also by id and order),
`cell-count-mismatch` and `no-shared-rows`. `Add-PrevPassResult` passes any reason through; the
analyzer and closer hold no allowlist of reasons (checked by grep).

### Inventory

| Function | Change |
|---|---|
| `Test-PrevPassIdProperty` (new) | the id-property test `Get-PrevPassCellKey` already used, shared |
| `Test-PrevPassBlankCell` (new) | S3 |
| `Get-PrevPassCellIdNames` (new) | the sorted id property names of a cell |
| `Get-PrevPassIdBasis` (new) | S1; returns one bool per position |
| `Get-PrevPassRowKey` | `$idBasis` is a scalar (broadcast) or one entry per position; else throws |
| `Merge-PreviousPeriodRows` | S5, collect cells, S6, S2, S1, index; S4, S7, S8 before `ok` |

### Flow

1. Existing checks, then S5 on the dimension list.
2. Collect current data cells (raw cells when aligned, else normalized values) and previous data
   cells; totals and subtotals are skipped as before. S6 on every previous row.
3. S2, then S1, then both indexes; a duplicate key is `ambiguous-keys` as before.
4. Shared-row audit and candidate collection as before, then S4, S7, S8.
5. Exhaustiveness checks and commit unchanged.

### Files touched (estimate)

`skill/scripts/Get-SwydoReport.ps1` (the pass only), `tests/Test-Extractor.ps1`, this build folder,
`memory/DECISIONS.md` (one index line), the generated build index.

### Alternatives rejected

- Matching a previous row on its non-blank positions. It would fold October's two-campaign rows
  into November's one-campaign rows and misstate the audit.
- Refusing every multi-dimension table. Two-dimension tables with real ended rows are where the
  pass earns its keep (QCU: the Auto Loans campaign, MS5, MS20).

## 5. Production-readiness checklist

- Security: no credential path touched. The live measurement ran the extractor and analyzer into a
  scratch folder, read only the analyzed facts, and deleted both raw pulls.
- Performance: one extra pass over cells already in memory; no extra fetch.
- Error states: each refusal is a named reason that reaches the client-safe warning.
- Testing/gates: Extractor 555 to 581 assertions; the other suites unchanged.
- Docs: none user-facing; `skill/SKILL.md` already describes tables "not fully checked".
- Migration/rollback: behaviour-only; `-NoPreviousPass` still disables the pass.

## 6. Acceptance criteria

- AC1: a two-dimension table whose previous pull is blank or grouped at one position adds no row
  (MS1 to MS4). Fails on base: both rows added.
- AC2: previous cells without ids, against current cells with ids, match by label (MS12 to MS14).
- AC3: a genuine ended row in a two-dimension table is still added, with or without a comparison
  column, and past a position blank on both sides (MS5, MS6, MS17, MS20).
- AC4: measured on the live QCU November report, base and fixed pulled back to back. Findings go
  from 72 to 68, and the four removed are exactly the location findings. `GAP_WARNINGS#2` goes from
  2 to 3 tables, with the location table added as `key-shape-mismatch`. The Auto Loans campaign and
  conversion-action findings remain, and rows added go from 6 to 2. Headline cells changed: 0 of 37.
  Breakdown rows go from 81 to 77. The keyword table was not checked before
  (`non-exhaustive/previous-rows-not-total`) and is not checked now (`key-shape-mismatch`).
- AC5: every existing previous-pass assertion still passes.

## 7. Gates

`bash tools/run-gates.sh`, every leg green; Extractor 555 to 581, other suites unchanged.

## 8. Open questions

none — the owner asked for the fix on 2026-12-08 after the false findings reached a client draft.

## 9. Revision log

- rev-1 · 2026-12-08 · written from the QCU November 2026 rebuild: S1 per-position ids, S2 blank
  guard.
- rev-2 · 2026-12-08 · review-1 folded in: S2 only when both sides have rows; blank judged on the
  label, `(group)` included; S4 to S8 added; the bool-array signature replaced by a broadcast
  `$idBasis`; the incident traced to a grouped cell from the facts' `rowKey`. The first live run
  refused the real Auto Loans row because 'Bidding strategy status' is empty in both months, so S4
  now counts only positions the current side names (MS20). Measured flip set recorded in AC4.

## 10. Reuse audit

none — codebase-map not adopted; seam identified by reading
`skill/scripts/Get-SwydoReport.ps1` `Merge-PreviousPeriodRows`, `Get-PrevPassRowKey` and
`Get-PrevPassCellKey`, which this unit extends rather than adding a second keying path.
