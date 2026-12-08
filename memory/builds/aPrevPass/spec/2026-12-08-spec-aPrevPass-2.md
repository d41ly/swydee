# ORCH-aPrevPass-1 — a context trail per client, and a gate that backfills it from delivered reports

**Status:** CLOSED · rev-2 · 2026-12-08 · node a · Tier-2 · base e715bdde · streams orchestration · review 2026-12-08-review-aPrevPass-1 · landed b88a80c

## 1. Goal

Every report was written in a vacuum. The archive kept facts and report text, but no step read them
back, so a new report could not follow up its own recommendations and repeated mistakes an analyst
had already corrected. Verified on the Rentex November 2026 run: the October report the client
received named a tracking outage on the quote form and calls, and called out 'Local actions -
Directions' as a soft action; the November run knew neither, read the quote-form recovery as growth
and could not explain the fall in conversions. The owner's ask: keep a context trail of past
reports and recommendations, and make every client backfill it from the reports already delivered
whenever it is missing and can be built.

Deviations recorded here: the unit was built before this spec and in the primary tree on `main`
(moved to `branch/aPrevPass` before landing); it ships default-on, because the owner asked for the
behaviour itself; it spans three streams with ORCH-aPrevPass-1's sibling units in spec-1.

## 2. Scope (IN)

- `skill/scripts/Manage-SwydoContext.ps1` (new): the trail at `<archive>/<client-slug>/context-trail.json`.
  Entries keyed by period (YYYY-MM or YYYY-Qn) and kind (`report`, `final-sent` as sent after analyst
  edits and outranking `report`, `note` for clarifications). Modes `-Show`, `-ExportNotes` (the text
  passed to `Analyze-SwydoReport.ps1 -NotesFile`, so the trail reaches the facts as an owner
  annotation), `-Add`, `-List`, `-Gate`.
- The rollup: open recommendations and open data issues. The newest period's follow-up on an item
  decides; within a period the best-ranked entry decides. Ids R1.. and D1..; a later follow-up
  closes a data issue by id.
- `-Gate`, the blocking backfill gate: dates every delivered report (file name, title, date range,
  opening lines) and every archived swydee run (manifest period), and blocks when the most recent
  six delivered periods lack an entry, when no delivered-reports folder is known, or when a
  delivered file cannot be dated and no entry names it in `sourceFiles`.
- `skill/SKILL.md` Flow step 2c (gate, show, read the last delivered report, record user notes,
  export notes to every Analyze run) and step 7b (record each delivered report); the parameter
  table; `skill/analysis-playbook.md` worksheet sections for follow-ups and carried data issues;
  `skill/report-template.md` required `## Since last report` section.
- `skill/scripts/Manage-SwydoArchive.ps1`: the shared credential pattern catches a port, doubled or
  dot segments and JSON-escaped slashes in a share link.
- The Rentex and Quincy Credit Union trails were backfilled from their delivered reports (archive
  data, gitignored, not part of the commit).

## 3. Non-goals (OUT)

- No figures in the trail that a later report would cite as data: the trail holds words; the facts
  snapshots stay the record of numbers. Figures reach a report only through the annotation rules.
- No recursive scan of the delivered-reports folder (working subfolders hold drafts and runs).
- No automatic reading of PDFs by the script: the model reads the files the gate lists.
- Trend reports get no entry of their own (it would replace the month's report entry).
- Deferred to the backlog: a trail-aware fan-out slice (today the orchestrator carries it).

## 4. Design

- One JSON file per client beside the archive's snapshots, written atomically with a `.bak` of the
  previous version, credential-scanned fail-closed on every write and every output (`-Show`,
  `-ExportNotes`, `-List`, `-Gate`). Every mode except `-Add` is read-only and creates nothing.
- `Test-TrailEntry` validates kinds, periods, ids (R/D, case-sensitive, unique), follow-up refs,
  text length and `sourceFiles` (bare names). A note may not carry recommendations, because the
  rollup reads recommendations from report and final-sent entries only.
- A second `note` for a period merges into the first (de-duplicated by text, follow-ups by ref);
  `-ReplaceNote` replaces. Any other kind replaces the same period and kind.
- Client resolution goes through the archive registry; an unregistered `-ClientId` without a name is
  refused, so unrelated clients cannot share the generic `client` folder. The gate prints a note
  when the name is not registered.
- Dating: a quarter or month named in the file name outranks a date range in it (the Rentex October
  PDF is saved with a September range; flagged for checking). Markdown/HTML: the first heading is
  read on its own first; a month-only title takes its year from the delivery-date prefix and is
  flagged; the body is read last. The month-only fallback is case-sensitive so the verb "may" is not
  May.
- The gate's window counts delivered periods when the client has any; an archive-only period is then
  `optional`, so undelivered swydee runs cannot push a delivered report out of the window.
- Exit codes: 0 PASS, 3 BLOCKED (with the reasons and what to read, oldest first), 1 unreadable trail
  or refused credential, 2 bad arguments. SKILL.md: any non-zero exit blocks the report.

## 5. Production-readiness checklist

- Security: fail-closed credential scan on input, the re-serialised JSON, and every printed output;
  the widened pattern is shared with the archive tool (Test-Archive unchanged at 94).
- Data integrity: atomic write and `.bak`; no cross-client folder mixing; note merge instead of
  silent replace; newest-follow-up-wins rollup with ranking inside a period.
- Error states: every refusal names its reason; the gate distinguishes the three blocking reasons.
- Observability: `-List` and `-Show`; the gate prints where each period came from.
- Testing/gates: `tests/Test-Context.ps1` (68 assertions) added to `tools/gate-legs.json`.
- Docs: SKILL.md steps 2c and 7b, the parameter table, the playbook and the template.
- Migration/rollback: additive; the trail is new data; revert removes the step and leaves the file.

## 6. Acceptance criteria

- AC1: a report run cannot proceed past step 2c while the gate is non-zero (SKILL.md wording).
- AC2: the gate blocks for a delivered period without a covering entry, for no known reports folder,
  and for an undated delivered file; it passes once entries (or `sourceFiles`) account for them.
- AC3: the rollup closes an item on done/superseded, re-opens it on a later not-done, and prefers a
  same-period final-sent over a report.
- AC4: no share link reaches the trail or any output, in all five tested link variants.
- AC5: the real Rentex and Quincy Credit Union trails pass the gate.

## 7. Gates

`bash tools/run-gates.sh`, all legs, including the new `Test-Context (context trail + backfill
gate)` leg. Context 68 assertions; Archive unchanged at 94.

## 8. Open questions

none — the owner asked for the default-on gate; deferred items are backlog rows (ORCH-aPrevPass-2).

## 9. Revision log

- rev-1 · 2026-12-08 · built with the owner during the Rentex November run and the Rentex and
  Quincy Credit Union backfills; spec written at landing.
- rev-2 · 2026-12-08 · review-1 folded in: gate false passes (no folder, undated files, archive
  periods filling the window), cross-client folder mixing, rollup ordering and data-issue closing,
  title-first dating, note merge, credential pattern and `-List` scan, read-only `-Gate`, SKILL.md
  seams (notes file on every Analyze run, Mode C, fan-out, exit codes).

## 10. Reuse audit

none — codebase-map not adopted; seam identified by reading
`skill/scripts/Manage-SwydoArchive.ps1` `Resolve-ClientSlug` (the registry and the credential
helpers, dot-sourced rather than copied) and `skill/scripts/Analyze-SwydoReport.ps1` `-NotesFile`,
which already turns owner notes into a traced annotation, so the trail reuses that path instead of
a new facts block.
