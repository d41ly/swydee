# EXTR-aPrevPass-1 — the previous period seen in full (previous-only rows, full previous month, pinned period)

**Status:** CLOSED · rev-2 · 2026-12-08 · node a · Tier-2 · base e715bdde · streams extraction+analysis · review 2026-12-08-review-aPrevPass-1 · landed b88a80c

## 1. Goal

The comparison period was never seen in full. Swydo returns a widget's rows from the primary window
only and hangs the previous values on those rows, so a row that existed only in the previous period
vanished. Verified on Rentex, November 2026 against October: 'Local actions - Directions' made up
517 of October's 615.59 conversions, was excluded from November's reporting, and the report could
not see it, so it misread the fall in conversions. The owner's ask: the tool must pull the
comparison period on its own and review its data.

Three ids land together because the code interleaves: EXTR-aPrevPass-1 (the previous-period pass),
EXTR-aPrevPass-2 (the full previous calendar month as the compare window for one-month reports, and
`-Period YYYY-MM`) and ANLZ-aPrevPass-1 (how the analyzer and closer treat previous-only rows).
EXTR-aPrevPass-2's compare-window code and the closer's owner-note rule were written by an earlier
session on 2026-12-07 and left uncommitted in the primary tree; this unit reviewed and landed them.

Deviations recorded here: built before this spec and in the primary tree on `main` (moved to
`branch/aPrevPass` before landing); default-on rather than dark, because a report that cannot see
the previous period is the defect itself (`-NoPreviousPass` opts out); three streams in one unit.

## 2. Scope (IN)

- `Get-SwydoReport.ps1`: for every data widget with non-time dimensions, inherited dates and a
  complete current table, fetch the previous window as its own static primary; merge rows present
  only there (`previousOnly`, current 0 for metrics the analyzer would sum, else null) when both
  tables reconcile to their totals and the merged comparison column stays within its total; audit
  the comparison column on shared rows; record `meta.previousPass` and surface incomplete checks as
  `GAP_WARNINGS`. Merge keys use the cell id when present; duplicate keys skip the widget.
- `Get-SwydoReport.ps1`: a one-calendar-month report compares against the whole previous calendar
  month once proven (`Invoke-MonthCompareProbe`), else the same-length window; `-Period YYYY-MM`
  pins a static month, validated before any network call, recording `periodPinned`,
  `pinnedPeriod` and the dashboard's `savedDateRange`.
- `Analyze-SwydoReport.ps1`: previous-only rows carry no current display or change and are counted
  apart (`previousOnlyRows`, `previousOnlyShown`); `ANOM_PREVIOUS_ONLY` (major at 5% or more of
  that table's previous total by the raw ratio, or when the share is unknown), with a
  previous-window scope clause; segment divergence measured against the total without previous-only
  rows; calendar-length and seasonality caveats (none of the latter for a year-over-year window);
  `meta.factsVersion` 4 to 5.
- `Test-ReportNumbers.ps1`: owner-note figures and share figures never back a comparative claim.
- `Resolve-SwydoMetric.ps1` and `tools/Verify-DerivedMetrics.ps1`: a breakdown with previous-only
  rows is complete when every current and previous-only row is shown; facts version 5 accepted.

## 3. Non-goals (OUT)

- No change to how the comparison column itself is computed: the separate pull adds rows and audits;
  it never replaces a value.
- Time-dimension widgets (Month, Week, Quarter, Year and similar) are not re-pulled.
- Deferred (backlog): EXTR-aPrevPass-3 (one-way audit; null `dateRange` handling), ANLZ-aPrevPass-2
  (no finding when the pass did not run), ANLZ-aPrevPass-3 (Forecast wording on previous-only rows).

## 4. Design

- The pass reuses the probe's static-window fetch (`New-ComparePeriodFrom`) with the previous
  window as primary, so its comparison column is the window before that; only its primary cells are
  read. It runs inside the run budget; a budget-out widget is recorded, never retried silently.
- Reconciliation guards the merge: a top-N cut, a failed fetch, an own date range or ambiguous keys
  add nothing and are named in `meta.previousPass.widgetsNotChecked`, which feeds one client-safe
  warning. The extractor's additive rule mirrors the analyzer's `Test-Additive` and `Test-Summable`
  (split on the first colon); a parity test pins the copy.
- The analyzer marks rather than hides: the previous value stays traceable, but the row cannot be
  quoted as a change, and the closer refuses a share standing in for a change.

**Measured flip set** (the seventh disclosed change to the default output; live Rentex report,
November 2026 pinned with `-Period`, two pulls of the new extractor with and without the pass,
analyzed by the committed analyzer at `e715bdde` and by this unit):

| Comparison | Findings | Statements changed | Headline cells changed | Rows |
|---|---|---|---|---|
| default output before vs after | 28 to 30: +1 `ANOM_PREVIOUS_ONLY` (Directions, 517, 84%, major), +1 `GAP_WARNINGS` (2 widgets not checked: a top-N keyword table, an ambiguous-key table) | 2 (`ANOM_SEGMENT_DIVERGENCE`, now against the total without the previous-only row) | 0 | 71 to 72 (1 previous-only) |
| analyzer changes alone | 28 to 28 | 0 | 0 | 71 to 71 |

Marker: `meta.factsVersion` 4 to 5. Not measurable cell by cell: the compare window of a one-month
report moves from the same-length window to the whole previous month (Rentex November: 2-31 October
to 1-31 October; October: 31 August-30 September to 1-30 September), which changes every previous
value and change in such a report whenever the two months differ in length. The committed extractor
cannot pin a month and the dashboard's saved range has since moved, so no like-for-like pull exists;
the window is recorded in `meta.periodResolved` on every run. Before review-1's fix the pass also
merged five rows of the top-N keyword table; the reconciliation guard now refuses that table.

## 5. Production-readiness checklist

- Security: no new credential path; the extraction keeps its key handling; raw extractions used for
  the measurement were deleted after it.
- Performance: one extra fetch per eligible widget inside the run budget (the Rentex pull: 27 widgets,
  unchanged wall-clock class); time-dimension and ineligible widgets are skipped before fetching.
- Error states: every skip has a reason in `meta.previousPass`; a budget-out or incomplete check
  becomes a warning, never a silent pass.
- Testing/gates: Extractor 365 to 555, Analyze 742 to 806, Closer 166 to 184, ResolveMetric 268 to
  270 assertions, all suites green; ps hygiene clean.
- Docs: SKILL.md Mode A notes, the parameter table, Comparison basis note; the template's
  previous-only rule.
- Migration/rollback: facts version 5 is accepted alongside 3 and 4 by the derived-metric tools;
  `-NoPreviousPass` restores the old extraction behaviour without a revert.

## 6. Acceptance criteria

- AC1: on the live Rentex November pull, 'Local actions - Directions' appears as a previous-only row
  and as a major `ANOM_PREVIOUS_ONLY` (measured above).
- AC2: no headline cell moves because of the pass (measured: 0).
- AC3: a top-N, failed, own-range or ambiguous table adds no rows and is reported as not checked.
- AC4: a previous-only row cannot be quoted as a fall to 0 through the closer.
- AC5: `-Period` rejects malformed, current and future months before any network call.

## 7. Gates

`bash tools/run-gates.sh`, every leg green, with the per-suite counts in section 5 and the new
Context suite from ORCH-aPrevPass-1.

## 8. Open questions

none — deferred items are backlog rows EXTR-aPrevPass-3, ANLZ-aPrevPass-2 and ANLZ-aPrevPass-3.

## 9. Revision log

- rev-1 · 2026-12-08 · built during the Rentex November run after the owner's correction; the
  compare-window code from the 2026-12-07 session folded in.
- rev-2 · 2026-12-08 · review-1 folded in: reconciliation guard against top-N tables, no merge on a
  failed fetch, id-based keys with an ambiguity skip, additive parity with the analyzer, own-range and
  time-dimension skips, `-Period` validation first; previous-only rows without a current figure,
  divergence without them, scoped and raw-ratio severity, the year-window caveat, shares
  non-comparative in the closer; facts version 5 with the measured flip set.

## 10. Reuse audit

none — codebase-map not adopted; seam identified by reading
`skill/scripts/Get-SwydoReport.ps1` `New-ComparePeriodFrom` and `Invoke-MonthCompareProbe`, whose
static-window fetch the pass reuses instead of a second fetch path, and
`skill/scripts/Analyze-SwydoReport.ps1` `Get-BreakdownFindings` and `Get-ScopeDisclosure`, which the
new finding and its scope clause extend.
