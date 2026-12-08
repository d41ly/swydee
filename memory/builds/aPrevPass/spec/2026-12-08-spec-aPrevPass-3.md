# ORCH-aPrevPass-3 — delivered reports recorded in the context trail without a manual step

**Status:** CLOSED · rev-2 · 2026-12-08 · node a · Tier-2 · base e23e8eb6 · streams orchestration · review 2026-12-08-review-aPrevPass-2 · landed e38ce4a

## 1. Goal

Recording what the client was actually sent was manual. After the Rentex November 2026 report was
sent (a dashboard PDF dropped into `C:\projects\rentex\reports`), someone had to read the PDF,
notice that the analyst had cut the third summary bullet, the calls insight and the whole Data notes
section, and hand-write a `final-sent` entry that repeated swydee's own `report` entry. The gate
(ORCH-aPrevPass-1) blocks the next report until that happens. The owner's ask: a tool that accounts
for the deposited reports automatically.

Deviation recorded here: ships default-on (step 2c runs it every report), because the owner asked
for the automation itself; it writes only an entry the gate would otherwise force by hand, and never
replaces one.

## 2. Scope (IN)

- `skill/scripts/Manage-SwydoContext.ps1 -Sync`: for each delivered file in the reports folder (given
  or remembered; never the unconfirmed `.\reports`) not named in any entry's `sourceFiles`, dated to a
  period with no `final-sent` entry and with swydee's own `report` entry: read its text (PDF through
  `pdftotext.exe`, found on PATH, in Git for Windows, or `-PdfToText`; Markdown; HTML; `.docx` without
  tracked deletions), compare every copy of the period with the archived run the report entry names in
  `archiveRun` (an entry without it: every run for the period, only if they all make the same
  recommendations), and record the `final-sent` entry when every copy carries the protected sections
  as sent by swydee.
- The entry: swydee's `report` entry (summary, recommendations with their ids, follow-ups, data
  issues, account facts, corrections), every copy in `sourceFiles` (the PDF first), `archiveRun`, and
  one correction naming each sentence removed (with its section) and each passage added.
- `archiveRun` on trail entries (validated as an archive folder name); SKILL.md step 7b records it.
- Everything else is listed under `Need a read` with the reason and the changed protected lines:
  a changed recommendation or follow-up, text added inside the recommendations, under half of
  swydee's sentences found, an unreadable file, no swydee entry or archived run, a file it cannot
  date or whose period conflicts. Read requests are limited to the gate's window (`-Window`).
- `-Gate` points at `-Sync` when a period is `NEEDS-FINAL-SENT`; `SKILL.md` step 2c item 0 runs
  `-Sync` before `-Gate`, step 7b says the sent version needs no manual step, the parameter table.

## 3. Non-goals (OUT)

- No reading of scanned (image-only) PDFs or `.doc`: they are listed for a read.
- No automatic entry when the recommendations changed: the trail's R ids and follow-ups would be
  wrong, so a person (or the model) writes that one, starting from the lines `-Sync` prints.
- No file-system watcher or schedule: the record happens at the next report run (step 2c) or when
  `-Sync` is run after the user says a report was sent.
- `-Sync` never replaces an existing `final-sent` entry and never acts on a period without swydee's
  own `report` entry.

## 4. Design

- Comparison is sentence-level on normalised text (Unicode-folded, dashes, quotes and spaces
  unified, Markdown emphasis removed, a word broken at a hyphen re-joined, lower case). Swydee's
  report is split into items per body line with their H2 section; the H1 title is skipped (a
  dashboard prints its own). Fragments under 12 characters prove nothing and are not counted.
- The delivered text first loses lines a PDF repeats on every page (header, footer, widget labels)
  and bare page numbers. Added text is looked for only inside the stretch the matched sentences
  cover, so a dashboard's own headings and widget pages around the narrative are not read as edits.
- Protected sections: `Since last report`, `Recommendation(s)` (with `What we need from you`), `What
  we will watch` and `Next steps`, at any heading level (numbering and emphasis stripped), until the
  next heading at that level or above. They are compared as ONE normalised block that must appear in
  the sent copy word for word and in order, with nothing after it on the page where it ends (pdftotext
  marks page breaks), so an inserted word, a changed status, a moved, dropped or appended item fails.
- Several copies of one period are decided together: any copy that fails sends the period to a read.
- A share link in any disguise (split by a line break, a tag or an invisible character) is caught by
  `Test-LooseCredential`; added passages are dropped when the file carries one anywhere, and the entry
  and the whole output are checked before anything is written.
- Writes go through the shared `Save-Trail` (atomic, `.bak`, credential scan); `-Add` uses it too. An
  added passage that matches the credential pattern is dropped from the correction; the whole entry
  and all output are scanned fail-closed.
- Exit 0 = nothing left to read; 3 = something needs a read, or no reports folder is known; 2 = bad
  arguments (`-PdfToText` not a `.exe`, `-Window` below 1); 1 = unreadable trail, or an output that
  would carry a share link (nothing written).

## 5. Production-readiness checklist

- Security: delivered text reaches the trail only as sentences in a correction, after the loose
  credential check and the fail-closed scan; `pdftotext` must be a `.exe`, reads a copy with a fixed
  name in a fresh temporary folder (always removed), and is stopped after 60 s; a `.docx` over 50 MB
  is not read.
- Data integrity: never replaces a `final-sent` entry; copies swydee's entry only when the sections
  that carry recommendations and follow-ups match; idempotent (a recorded file is named in
  `sourceFiles` and skipped next time).
- Error states: every file it does not record has a reason; out-of-window files are counted, not
  listed.
- Observability: one line per recorded file with sentences found, items removed, passages added and
  the archived run compared.
- Performance: one `pdftotext` call per unrecorded file; the Rentex folder (9 files) runs in about 2s.
- Testing/gates: `tests/Test-Context.ps1` 68 to 117 assertions (comparison units, each review
  repro, PDF through a compiled stand-in `pdftotext.exe`, `.docx`, end to end with the gate);
  mutation-checked (disabling the block comparison fails 17, ignoring `archiveRun` fails 4).
- Docs: SKILL.md step 2c item 0, step 7b, the parameter table.
- Migration/rollback: additive mode; revert removes it; entries it wrote stay valid trail entries.

## 6. Acceptance criteria

- AC1: on a copy of the real Rentex archive without November's `final-sent` entry and with the
  report entry's `archiveRun`, `-Sync` records the sent PDF as `final-sent` with the three cuts the
  analyst made, and the gate passes (measured: 44 of 57 sentences found, 8 cut, 0 added). Without
  `archiveRun` it goes to a read, because the three November runs recommend different things.
- AC2: a changed, moved, dropped or appended recommendation or follow-up, or copies that disagree,
  are never recorded automatically (one test per review repro).
- AC3: a second run changes nothing; files already on record or outside the window are not listed.
- AC4: no share link reaches the trail or the output from a delivered file.
- AC5: the real Quincy Credit Union folder yields no wrong entry (measured: 0 recorded, 10 on record,
  2 older periods left alone).

## 7. Gates

`bash tools/run-gates.sh`, all legs; Context 117 assertions.

## 8. Open questions

none.

## 9. Revision log

- rev-1 · 2026-12-08 · built after the owner asked for automatic recording of deposited reports,
  following the hand-recorded Rentex November `final-sent` entry.
- rev-2 · 2026-12-08 · review-2 folded in: whole-block comparison of the protected sections with a
  nothing-after rule, `archiveRun`, copies decided together, protected headings at any level, loose
  credential check before any write, `.exe`-only pdftotext on a safe copy with a time limit, `.docx`
  cap and tracked deletions, -Window and exit-code fixes.

## 10. Reuse audit

none — codebase-map not adopted; seam identified by reading `skill/scripts/Manage-SwydoContext.ps1`
`Get-FilePeriod`, `Test-DeliveredFile` and the gate's manifest dating (reused for dating files and
finding archived runs) and `Test-TrailEntry` (the copied entry is validated by it before writing).
