# Session kickoff manifest — swydee

<!-- kickoff-manifest: v1.1 · instantiated from coding-governance skills/session-kickoff/MANIFEST-TEMPLATE.md -->
<!-- manifest-audit
last-audit: 2026-12-08T16:50:29+02:00 @ d6ccfb3a88ff03134232ce677cf513e470b51d89
watch: AGENTS.md; skill; tests; tools; scripts; memory-tree; memory-recall; .memory-tree.conf
verify-paths: AGENTS.md; memory/builds/aCanonicalClient/spec/2026-07-07-spec-aCanonicalClient-1.md; tools/gate-legs.json
check-script: scripts/manifest-check.sh
-->

The project layer read by the generic `/session-kickoff` skill (the engine). Precedence on
conflicts: **`CLAUDE.md` > this file > the skill** — flag any conflict so it gets fixed. Keep
this file SHORT: it holds only what the engine can't derive from git or `CLAUDE.md`; the full
ruleset lives in `AGENTS.md`, referenced — not duplicated — here.

> Note on that precedence line: `CLAUDE.md` is a one-line `@AGENTS.md` import, and `AGENTS.md` is
> the project-agnostic playbook instantiated. So that it cannot outrank swydee's own project layer,
> `AGENTS.md` carries an explicit project-layer deferral right after its version marker: on any
> swydee-specific fact, **this file wins and `AGENTS.md` is the thing to fix.**

## The ratchet — how this file stays true

- Every kickoff audits this file (engine Step 2b runs `manifest-check.sh`) and repairs drift on the
  spot — fix or delete stale rows; a deep restructure becomes a flagged task instead.
- Every work-unit that changed what this file front-loads writes the delta back before wrap-up — a
  gate command, entrypoint, governing doc, layout/branch convention, a trap hit, a doc/memory claim
  found stale, or **a fact the session had to re-derive that this file should have front-loaded**
  (the accretion trigger); no delta → no touch.
- `last-audit` is an assertion of verification, re-stamped ONLY after actually re-verifying §B, with
  a delta line (`manifest-audit: delta <none|summary incl. deletions> · watch-commits-since-stamp:
  <n>`, n counted from the OLD stamp before re-stamping) in the commit message; the gate goes red
  whenever `watch` files move past the stamp.
- Stamp rule: sha = `HEAD` on the default branch, else `git merge-base origin/main HEAD`. Note the
  consequence on a long-lived branch: that merge-base does NOT advance, so a re-stamp legitimately
  changes only the datetime. That still counts — the check compares the block's value against its
  parent, and any change satisfies it. A re-stamp that changes nothing is silently not a re-stamp.
- Dated entries (corrections, traps) carry a prune-when condition and are DELETED once it holds.
- A claim whose truth lives in another repo is tagged `(cross-repo — verify at use)` and sits
  outside the `last-audit` assertion — watch pathspecs are single-repo.

## §A — Task (the agent DERIVES this per kickoff — the user does NOT fill it)

The agent fills §A from the `/session-kickoff` message plus the adjacent memory (the decision logs,
backlog, ledger) and the code — to the fullest extent possible. It uses **`AskUserQuestion`** ONLY
for a field it genuinely cannot derive to any extent (a real fork between approaches, or a non-code
prereq only the user knows). The template below is the *shape the agent fills*, not a form the user
completes.

> - **Title:** …
> - **Goal (1–2 sentences):** …
> - **IN scope:** …
> - **OUT / non-goals** (explicit cut-line): …
> - **Acceptance check** (the observation that proves THIS change — a test it adds, a gate it
>   moves, an observed behavior; *not* an unrelated green check): …
> - **Gates it must pass:** …
> - **Risk tier:** design-pass | direct

## §B — Orientation (derived at instantiation; re-audited every kickoff per the ratchet above; accretes)

- **Repo layout:** primary checkout at `C:/projects/swydee`, which stays on `main`. Feature work
  happens in linked worktrees under `.claude/worktrees/<slug>/` — that path is excluded from
  tracking, so a worktree never appears as untracked noise. One node, one machine (tag `a`).
- **Remote · default branch:** `origin` (github `d41ly/swydee`) · `main`
- **Branch conventions:** feature work on `feat/<slug>` or `branch/<slug>` off `main`, merged back
  with a merge commit (`Merge <branch>: <summary>`); docs/status-only commits may land directly on
  `main`. **Nothing mechanically enforces this** — the branch-guard hook was declined at adoption.
- **Governing docs:** `AGENTS.md` is the ruleset. The **units index** (inside
  `memory/builds/aCanonicalClient/spec/2026-07-07-spec-aCanonicalClient-1.md`)
  is authoritative for what is shipped/deferred. Inside a GRANDFATHERED 2026-07 spec, the v2
  AMENDMENTS/review-override block at the top OVERRIDES the unit bodies below it; a post-cutoff spec
  has no such block and its body is already the folded text. `SKILL_BUILD_SPEC.md` §13 (hardened design)
  supersedes its §1–12 on any conflict. `data_gaps.md` = candidate analyzer rules, not ratified spec.
- **Governance playbook:** `AGENTS.md` (template v2.3), with its activity-scoped companion
  `parallel-coding-governance.domain-rules.md`. `CLAUDE.md` is a `@AGENTS.md` import.

### Pointer map (load the row(s) the task touches)

| Area / stream | Governing doc(s) | First code entrypoints |
|---|---|---|
| Swydo extraction (API/JWT/GraphQL/WS) | `SWYDO_REPORT_EXTRACTION_SPEC.md` · `memory/DECISIONS.md` §extraction | `skill/scripts/Get-SwydoReport.ps1` · `tests/Test-Extractor.ps1` |
| Single-report analysis + facts | `SKILL_BUILD_SPEC.md` §13 · `memory/DECISIONS.md` §analysis (U6 canonical total, U7a/U7b reconciliation, U9 rank precedence, U10 data-gap rules) | `skill/scripts/Analyze-SwydoReport.ps1` · `tests/Test-Analyze.ps1` |
| Trend / ledger pipeline | `memory/DECISIONS.md` §trend (U1–U5 master spec + units index) · §analysis (U7b) | `skill/scripts/Sync-SwydoTrend.ps1`, `ConvertTo-SwydoTrendFacts.ps1`, `Update-SwydoLedger.ps1`, `Analyze-SwydoTrend.ps1` · `tests/Test-Sync.ps1`, `tests/Test-TrendFacts.ps1`, `tests/Test-Ledger.ps1`, `tests/Test-TrendAnalyze.ps1` |
| Closer (report number verification) | `SKILL_BUILD_SPEC.md` §13.1 | `skill/scripts/Test-ReportNumbers.ps1` · `tests/Test-Closer.ps1` |
| Archive / client registry | `memory/DECISIONS.md` §trend (U1) | `skill/scripts/Manage-SwydoArchive.ps1` · `tests/Test-Archive.ps1` |
| Context trail + backfill gate + delivered-report sync | `memory/DECISIONS.md` §orchestration (ORCH-aPrevPass-1, ORCH-aPrevPass-3) · `skill/SKILL.md` steps 2c and 7b | `skill/scripts/Manage-SwydoContext.ps1` · `tests/Test-Context.ps1` |
| Skill orchestration + report voice | `skill/SKILL.md` · `skill/analysis-playbook.md` (how to analyze) · `skill/report-template.md` (report shape) · `memory/DECISIONS.md` §orchestration | `skill/SKILL.md` |
| Governance chain itself | `AGENTS.md` · `memory/HYGIENE.md` · `memory/README.md` | `tools/run-gates.sh` · `tools/gate-legs.json` |

### Gate commands (the merge bar)

```bash
bash tools/run-gates.sh                # every leg below, per-leg pass/fail; this IS the bar
bash scripts/manifest-check.sh         # manifest ratchet — standing line; path = check-script: above
```

Legs: the 11 PowerShell suites · ps source hygiene (+ its self-test) · memory hygiene (kit 2.2: 19 checks, 12 armed here)
(+ self-test) · the manifest ratchet (+ self-test) · memory-recall kit selftest + skill-drift ·
agent-instructions wiring (+ self-test) · agent-cap self-test · check-wiring self-test · the
run-gates canary.

**From PowerShell, `bash` is WSL, not git-bash** — a different git against a `/mnt/c` mount. Always
spell it out: `& "C:/Program Files/Git/bin/bash.exe" tools/run-gates.sh`, or run `.\tools\Run-Gates.ps1`,
which resolves git-bash by absolute path for exactly this reason (ORCH-aUniformLattice-1 moved it there
from the repo root).

ALL suites re-run green on every unit, not just the touched one (green-count contract: a unit is
additive on its suite's count; other suites' counts stay unchanged). Baseline at adoption:
2462 assertions across the 11 suites after EXTR-aMatchedShape-1 (ORCH-aPrevPass-1 added the Context suite) --
the total is the SUM of the per-suite figures, so an arithmetic slip is self-evident: Extractor 581,
Analyze 806, ResolveMetric 270, Forecast 256, Closer 184, TrendAnalyze 76, TrendFacts 24, Archive 94, Ledger 50, Sync 4, Context 117.
Was 2436 after ORCH-aPrevPass-3 (Extractor 555).
Was 2387 after EXTR-aPrevPass-1 + ORCH-aPrevPass-1 (Context 68).
Was 2045 across 10 suites after ANLZ-aModeledGap-8 (ANLZ-aDerivedMetric-1 added the ResolveMetric suite).
Was 1977 after ANLZ-aDerivedMetric-1, 1678 after ANLZ-aModeledGap-1 alone, and 1484 across 8 suites after EXTR-aStrictSchema-1 + the ANOM_BUDGET_CONSTRAINED impression-share fix.
Was 1473 after EXTR-aStrictSchema-1 alone (1446 after the impression-share fix alone),
1435 after ANLZ-aUniformLattice-9, 1413 after ANLZ-aUniformLattice-10, 1405 after EXTR-aUniformLattice-1 +
ANLZ-aCandidTally-1, 1276 after
ANLZ-aUniformLattice-8, and 1064 at adoption.

### Tier rule

Any change touching the extractor, a credential path, the closer contract, the facts schema, or
the default report surface is **design-pass**: a written spec (goal · scope · non-goals ·
acceptance) under `memory/builds/<slug>/spec/`, adversarially
reviewed, with the review verdict folded in BEFORE building — into the BODY with a `rev-N` bump for a
post-cutoff spec, as a top AMENDMENTS block only for the grandfathered 2026-07 ones — one
commit/review boundary per unit. Docs, additive tests, and template wording are **direct**.

Specs dated on/after **2026-08-04** must follow `memory/TEMPLATE-SPEC.md` (hygiene check 12); the
six migrated specs predate that and are grandfathered by filename date — never retrofit them.
Two gotchas the check will not explain: the status header wants an **8-char** base sha
(`git rev-parse --short=8 HEAD`, not the 7-char default), and a Tier-2 spec dated on/after
2026-08-04 needs a tenth `## 10. Reuse audit` section whose intended source is the codebase-map kit
— **not adopted here**, so write it by hand as `none — codebase-map not adopted; seam identified by
reading <file>:<line>`.

### ID + ledger protocol

**Two id eras, deliberately coexisting — they cannot collide, so both stay readable.**

- `U<seq>[a|b]` (U1..U10) is a **FROZEN legacy era**: cite verbatim, never renumber, never mint a
  new one. Its ledger is the **units index** table inside the U1–U5 master spec: every shipped unit
  has a row (Unit · Title · Spec link · Status), Status `SPEC` → `shipped` / `DEFERRED (<reason>)`.
  That table remains authoritative for *what shipped*.
- New records take `FAMILY-<slug>-<seq>` where FAMILY ∈ `EXTR` (extraction) · `ANLZ` (analysis) ·
  `TREND` (trend/ledger) · `ORCH` (orchestration), and slug = node tag + CamelCase adjective-noun,
  minted ONCE per session. Collision check: grep the whole `memory/` tree for
  `[A-Z]+-<slug>-[0-9]` and re-roll on any hit.
- **Work state** — who is touching what right now — is the GENERATED `memory/LIVE.md`, rendered by
  `memory-tree/gen_build_index.py --write` from build README front matter plus spec `**Status:**`
  headers. Never authored. The retired authored ledger is at `memory/archive/ledger/a.md`, the sole
  record of worktree names and seq high-water up to 2026-08-09. Distinct from the units index, which
  answers a different question (what shipped, not who is working).
- `FAMILIES` in `.memory-tree.conf` and the id families in `AGENTS.md` §6 MUST stay byte-identical;
  memory-recall keys its index digest on them, and `adopt-memory-recall.sh --check` is the leg
  that catches a drift.

### Current posture — dated corrections

*A correction OVERRIDES a stale doc/memory claim until the underlying staleness is fixed. Entry
shape: `<date> · <what is stale where> · <the correction> · prune when <condition>`. This section
starts empty and is prunable per-ENTRY — never delete the section itself.*

- *(none yet)*

### Environment traps worth front-loading

*This list ACCRETES — append the trap that cost this session time, prune the one that stopped being
true. Keep each to one line; link out for detail.*

- PowerShell **5.1** / .NET Framework only: no `&&`/`||`, no ternary, no `??` — parser errors.
- Source files are **pure ASCII**; non-ASCII glyphs are built via `[char]0x...` at runtime. Enforced
  by `tools/gate-lint/ps-hygiene.py`, which also catches case-only identifier collisions.
- PowerShell variable names are **case-insensitive**: `$Foo` and `$foo` are ONE variable. Function
  parameters are function-scoped and safe; two names at the SAME scope are not.
- Hardened scripts are reused via `-DefineOnly` dot-sourcing (functions-first pattern) and are
  **never behaviorally modified**; guard captured vars with the `$my*` prefix when dot-sourcing.
- `@($null).Count -eq 1`: always `@(...)`-wrap collections before `.Count`/indexing.
- **`PSModulePath` is inherited, so a suite's result used to depend on which shell started the bar.**
  Under a PowerShell 7 parent the 5.1 children inherited pwsh's module path, never searched their own
  `v1.0\Modules`, and `Get-FileHash` stopped resolving — `Test-Archive` lost 6 assertions while the
  identical tree was green from git-bash. `tools/run-ps-suite.sh` now `unset PSModulePath`, so 5.1
  rebuilds its default. Verified 2026-08-05 green from both parents (ORCH-aUniformLattice-1). Any NEW
  launcher that spawns `powershell.exe` must do the same, or it reintroduces the split.
- **PS 5.1 hides every non-2xx body from a stream read.** `Invoke-WebRequest` drains the response
  stream before it throws, so `Response.GetResponseStream()` reads `''`; the body is in the caught
  ErrorRecord's `ErrorDetails.Message`. Read it via `Get-HttpErrorBody`. Missing this made a Swydo
  schema change (`socketId` dropped from `Widget.fields`, 2026-10-06) look like 44 slow widgets
  instead of one 400 (EXTR-aStrictSchema-1). Swydo's GraphQL has introspection DISABLED, so a
  schema change is only discoverable from its validation errors.
- **Swydo's validation error names no field** - just `GraphQL validation failed.` Find the dropped
  field by sending each selection of the failing query ALONE via `Invoke-ProbeRequest` (dot-source
  `-DefineOnly`, mint the JWT, no socket needed for `report{...}`). Found this way 2026-11-11:
  `Report.teamName` was replaced by `Report.team{id name}`.
- Swydo orders the lists inside grouped cells **non-deterministically**: three QCU widgets differ
  between ANY two extractions of the same report, including two runs of identical code. A
  byte-comparison of two extractions is therefore only meaningful per-widget and after excluding
  `raw` (which carries per-query node ids). Verified 2026-08-04 by running the pre-change extractor
  twice. Prune when a run-to-run diff of unchanged code comes back empty.
- The default single-report output path must stay **byte-for-byte unchanged** — every change is
  additive-in-facts (new `meta` fields / findings only). TWO reviewed, disclosed waivers now exist, and
  `meta.canonicalVersion` names which algorithm produced an artifact. **1->2** is the U9 flip-set
  waiver (D1/D3), where a zero-dim KPI superseding a doc-earlier table total changes the flipped cells.
  **2->3** is ANLZ-aUniformLattice-6, whose entire flip set is the `GAP_NO_ACCOUNT_TOTAL` statement
  wording plus its new `evidence.byReason`, with membership provably unchanged. Both disclose in-facts.
  A THIRD disclosed change is ANLZ-aUniformLattice-8, marked by **`meta.factsVersion` 1->2** rather
  than by `canonicalVersion` (the headline algorithm is untouched): it is the first SUBTRACTIVE change
  to the facts shape, making `breakdowns[].rows[].valuesById` collisions-only and reclaiming 37% of the
  document. Its flip set is exactly those rows, the new `valuesByIdScope`, and the version marker.
  The FOURTH is ANLZ-aCandidTally-1, marked by **`canonicalVersion` 3->4 AND `matrixVersion` 1->2**
  together: every rule selected a metric by its ID and then read its cell by display NAME, so a widget
  carrying two comparer-equal display names, or one blank, published the first holder's number under
  the second metric's id in BOTH layers. A key-resolution change under an unchanged reduce moves the
  marker of every layer whose published values it changes - that is the positive rule, ratified by
  ANLZ-aCandidTally-2, and it is why two markers move here rather than one. `meta.factsVersion` was
  left at 2 by that unit because every added key is additive; it moved to 3 in the FIFTH below. Disclosure is `canonical.keyBasis` plus
  `canonical.ambiguousWith`, ids only, and the info finding `GAP_METRIC_NAME_AMBIGUOUS`.
  One residual is deliberately UNMARKED: a breakdown-only flip on a dimensioned no-total widget moves
  no marker at all, because no marker names the breakdown layer. That was the owner's call and it is
  pinned rather than latent.
  A fifth disclosed change needs its own MEASURED flip set before it lands.
  The FIFTH is EXTR-aUniformLattice-1, marked by **`meta.factsVersion` 2->3** and by
  `meta.compareBasis`: the previous-period column used to come from the dashboard's saved compare
  selector, unrecorded and volatile, so every delta was computed against an unknown baseline. The
  extractor now COMPUTES the window, passes it explicitly as `{start,type:FROM}`, and records both in
  `meta.periodResolved`. `referenceCompareDate` is `ComparePeriod!` and cannot be omitted, so the
  fail-closed gate lives in the ANALYZER: `compareBasis='untrusted'` suppresses every comparative
  field.
  The SIXTH is ANLZ-aUniformLattice-9, marked by **`meta.factsVersion` 3->4**: row-level findings
  gained `dimension`, `metricId` and `scope`, and their STATEMENT text changed. A row share used to
  be a share of whatever its widget totalled, so `'CONTENT' is 100% of Impressions (617 of 617)` read
  as "Google is all Display" when 617 is 3% of the account. Statements now name the cut
  (`by Publisher platform / Placement`), join every dimension value in the row label, and disclose
  the denominator when the widget total is not the account total. MEASURED flip set on the live QCU
  report: 34 of 78 finding statements changed (ANOM_NEW 13, ANOM_CONCENTRATION 11,
  ANOM_SEGMENT_DIVERGENCE 8, ANOM_EFFORT_NO_RESULT 2), 4 sub-scope and 1 over-scope disclosure
  added, finding COUNT unchanged at 78, and **0 headline cells changed** - no number moved, only its
  labelling and denominator disclosure. `canonicalVersion` and `matrixVersion` did not move.
  The SEVENTH is EXTR-aPrevPass-1, marked by **`meta.factsVersion` 4->5**: rows that exist only in the
  previous period are merged by a separate pull of that window (`previousOnly`, no current figure,
  counted apart from `rowCount`), `ANOM_PREVIOUS_ONLY` reports them, `meta.previousPass` records the
  check, and a one-calendar-month report compares against the whole previous month. MEASURED flip set
  on the live Rentex November 2026 report: findings 28 -> 30 (+1 ANOM_PREVIOUS_ONLY, +1 GAP_WARNINGS),
  2 ANOM_SEGMENT_DIVERGENCE statements re-scoped, **0 headline cells changed**, 1 row added; the
  compare-window move (Oct 2-31 -> Oct 1-31) changes previous values wherever the two months differ in
  length and is recorded per run in `meta.periodResolved`, not measured cell by cell.
  An eighth disclosed change needs its own MEASURED flip set before it lands.
- Every write path keeps its **fail-closed credential gate**; only `ConvertTo-SwydoTrendFacts`
  and `Analyze-SwydoReport` may open raw extractions.
- The model does no arithmetic: all numbers are computed in PS and must trace through the
  closer (`Test-ReportNumbers.ps1`); an untraceable number blocks publish.
- Suite output is **not uniform** — six suites print `Test-<Name>: N passed, M failed.` and five
  print `RESULT: N passed, M failed`. Assert the **exit code**, never parse the prose.
- In PowerShell, bare `bash` resolves to **WSL**, not git-bash. Every kit script here is git-bash;
  use `& "C:/Program Files/Git/bin/bash.exe" <script>` from a PS wrapper.
- `core.autocrlf=true` (system + global) with a deliberately **additive** `.gitattributes` that pins
  only the paths this chain introduced. Do not add `* text=auto` or a `*.ps1` rule — the 28
  pre-existing blobs are already LF in the index and a repo-wide rule risks renormalizing them.
- The gate runner's canary rejects any leg whose `argv[0]` is not `bash`/`python`/`python3`, so the
  PowerShell suites run through `tools/run-ps-suite.sh` rather than invoking `powershell.exe` direct.
- PowerShell collapses a **returned empty array to `$null`** and a **returned one-element array to a
  scalar**. `ConvertTo-Json` then renders that `$null` as `{}` rather than `[]`, and a truthiness test
  counts the deserialized empty object as one real entry. Return `,@(...)` from any function whose
  result is a collection, and do NOT re-wrap such a result in `@()` at the call site - that nests it.
  This shipped as a false PROVIDER_FILTERED major (ANLZ-aUniformLattice-7).
- The facts document IS the report model's context budget. `platforms[].metrics` and the breakdown
  addressing keys are machine fields with no narrative content, and `skill/SKILL.md` carries an
  explicit read/skip list so the model does not spend attention on them. Before adding a per-row key,
  measure: `valuesById` reached 41% of the document (129,815 of 318,082 bytes) before being cut back.
- The previous-period column is NOT free. `referenceCompareDate` is `ComparePeriod!` - REQUIRED and
  non-null, measured at HTTP 400 three ways - so the extractor can never decline to send one. The
  window is computed by `Get-PreviousWindow` and passed explicitly at the ONE report fetch site;
  `$script:cp` deliberately keeps the report's SAVED spec because the three trend fetches and the
  field probe all pass `$null` and INHERIT it. Never assign the computed spec to `$script:cp`.
- `ps-hygiene` cannot tell a `$name` token inside a QUOTED STRING from an identifier, so a
  source-scanning assertion must not embed one; and it flags case-only collisions across the WHOLE
  file, so a new `$w1` collides with an existing `$W`.
- Two hygiene check-12 traps on a spec headed for `CLOSED`/`WONTDO`: the body must not contain the
  literal date-skeleton token `Y`+`YYY-MM-DD` anywhere (it reads as an unfilled placeholder even in
  prose), and §8's first non-blank line must START with `none` or `N/A`. `TEMPLATE-SPEC.md` says a
  "fully RESOLVED" §8 also qualifies, but the SCRIPT does not implement that — write `none — <why>`
  and record the resolution below it.
- memory-recall indexes **tracked files only** — `git add` a new record before expecting a query to
  find it.
- Filing a new record costs three hygiene legs beyond writing it: a `DECISIONS.md` index line has a
  **300-char cap** (check 7), any front-matter or spec-status change makes the generated build index
  stale (check 9 — re-run `memory-tree/gen_build_index.py --write`), and inside a
  build folder only `README.md STATUS.md prompts/ spec/ build/ reviews/` are allowed - `reviews/` is
  PLURAL and its files must be `<date>-review-<slug>-<seq>.md` (checks 4 and 5). A build folder is
  named for its SLUG alone: no date, no FAMILY prefix.
- A spec dated on/after the `SPEC_FORMAT_CUTOFF` may NOT carry a top-level `## AMENDMENTS` block:
  check 12 demands exactly the ten canonical `##` sections, so a review folds into the body with a
  `rev-N` bump logged in §9. The grandfathered 2026-07 specs use the older top-block convention.
- A fresh worktree can check out `.claude/skills/memory-recall/SKILL.md` with **CRLF despite the
  `eol=lf` pin**, which reds the recall skill-drift leg on an otherwise-clean tree. The committed
  blob is LF and `git check-attr` is correct, so this is a checkout artifact, not drift: fix with
  `git checkout -- .claude/skills/memory-recall/SKILL.md`. Do not "fix" it by re-scaffolding.
  Prune when a new worktree is observed to produce LF unaided.
- Swydo returns a **grouped cell** (`DimName` gives `(group)`) when one dimension value spans several
  entities, e.g. a location row in a month two campaigns ran. The same row is then keyed differently
  in a month with one campaign. The previous pass treats such a cell as naming nothing and does not
  check the table (EXTR-aMatchedShape-1); never key or match on a `(group)` label.
- The agent harness's PowerShell tool is **PowerShell 7.x**, not the 5.1 this project targets. Ad-hoc
  checks run through it will silently accept `&&`, ternaries and `??` that the real runtime rejects.
  Always spell out `powershell.exe -NoProfile -File <script>` for anything whose 5.1 behaviour
  matters; the gate legs already do this via `tools/run-ps-suite.sh`.
