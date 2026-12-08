# aPrevPass review 1 — adversarial build review before landing

**Status:** CLOSED · rev-1 · 2026-12-08 · node a · Tier-2 · base e715bdde

## 1. What ran

Five fresh-context finder lenses, run in parallel on the uncommitted diff at base `e715bdde`
(the full previous-month compare and owner-note closer change left uncommitted by an earlier
session, plus this session's previous-period pass, `-Period`, ANOM_PREVIOUS_ONLY and context trail):

| Lens | Scope | Findings |
|---|---|---|
| Extractor correctness + data integrity | `Get-SwydoReport.ps1`, `Test-Extractor.ps1` | 7 + 3 lesser |
| Analyzer + closer correctness | `Analyze-SwydoReport.ps1`, `Test-ReportNumbers.ps1`, their suites | 8 |
| Context trail security + integrity | `Manage-SwydoContext.ps1`, `Test-Context.ps1` | 8 + 2 lesser, all reproduced |
| Instruction/script seams | `SKILL.md`, playbook, template vs the scripts | 8 |
| Gates, coverage, governance | gate legs, hygiene, DoD | 8 + landing checklist |

No separate skeptic pass: most findings arrived with a reproduction on PowerShell 5.1, and each
fix agent was told to verify a finding against the code before fixing it and to say so if it was
wrong. One was refuted that way (analyzer item 5, below). The baseline gate run confirmed the one
red leg the governance lens predicted.

## 2. Result

Confirmed and fixed before landing (by class):

| Class | Example | Fix |
|---|---|---|
| Fabricated measurement | a previous-only row published as `0`, `-100.0%`, `hasComparison` true; the closer passed "fell 100.0% to 0" | previous-only rows carry no current display or delta; counted apart from `rowCount` |
| False disappearance | a row that fell below a top-N cut merged as "previous only" | rows are added only to tables whose rows reconcile to their totals (`non-exhaustive` otherwise) |
| Merge on a failed fetch | an incomplete or rejected widget received fabricated zero rows | merge only on a filled, fully paged current table |
| Key collisions | `A|B` vs `A/B`, duplicate labels, `(group)` | key on the cell id, else label; duplicates skip the widget (`ambiguous-keys`) |
| Additive drift | extractor gave ratio ids (value per conversion, per-session) a current 0 | mirrors the analyzer's additive AND summable rules; parity test over 140 ids |
| Share read as change | "84% of October's conversions" could back "dropped 84%" | share numbers are non-comparative in the closer |
| Missing scope | ANOM_PREVIOUS_ONLY share read as account-level on a partial widget | previous-window scope clause |
| Polluted divergence | every surviving row "diverged" against a total moved by the excluded row | divergence measured against the total without previous-only rows |
| Gate false pass | no reports folder, only undated files, or archive runs filling the window passed | each now blocks; window counts delivered periods |
| Trail integrity | unregistered ids shared one folder; same-period draft outranked the analyst's correction; a later not-done could not re-open | refused; ranking and newest-wins rollup |
| Credential | `swy.do:443/shares/K` and siblings slipped the pattern; `-List` printed unscanned | widened pattern; every output scanned |
| Instruction seams | Analyze re-runs dropped the trail note; Mode C skipped step 2c; a second note replaced the first | notes file on every Analyze run; Mode C items; note merge |
| Gate wiring | the new suite was not a gate leg (green by absence); hygiene leg red | leg added; case collisions renamed |

Refuted: analyzer item 5 (a previous-only row with a non-additive primary metric never reaches the
check) cannot occur with today's code; the guard was added anyway because the extractor's rule is a
hand-kept copy.

Deferred to the backlog: the Forecast tool's wording when an unaffected remainder holds a
previous-only row (safe refusal, misleading text); an info finding when the previous pass did not
run; a widget-total-only check for previous-only rows in the extractor's one-way audit; how a widget
whose `dateRange` is present but null should count (today: own range, skipped without a warning).

## 3. Measured cost

Five finders, two fix agents, about 1.3 M subagent tokens. Precision: 1 refuted of about 40 raised.
