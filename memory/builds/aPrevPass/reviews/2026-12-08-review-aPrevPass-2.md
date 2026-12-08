# Review 2026-12-08-review-aPrevPass-2 — ORCH-aPrevPass-3 (-Sync)

Tier-2 · node a · scope: `skill/scripts/Manage-SwydoContext.ps1` (`-Sync`, its helpers, the gate hint,
`Save-Trail`), `tests/Test-Context.ps1`, `skill/SKILL.md` steps 2c and 7b and the parameter table, on
`branch/aPrevPass` off `e23e8eb6`. Two finder lenses in parallel (correctness + data integrity;
security + integration seams), each told to reproduce what it reported; the author verified and folded
in. Both lenses ran their repros against the pure functions or a scratch archive.

## Findings

| # | Lens | Severity | Finding | Verdict | Fold-in |
|---|---|---|---|---|---|
| 1 | correctness | high | Sentences were matched anywhere in the sent text, so "Do not release ..." still matched "Release ..." | confirmed (ran) | the protected sections are compared as ONE block, in order, word for word |
| 2 | correctness | high | A follow-up status word ("partly" to "done") fell below the 12-character unit floor and was never compared | confirmed (ran) | covered by the block comparison (no floor inside the block) |
| 3 | correctness | high | Text after the last matched sentence was never scanned, so an appended recommendation passed | confirmed (ran) | nothing may follow the block on the page where it ends (pdftotext page breaks) |
| 4 | correctness | high | A recommendation deleted from its section but quoted in the summary still matched | confirmed (ran) | block comparison |
| 5 | correctness | high | With an .md and a .pdf for one period, the first file decided and the other was silenced; the gate then passed | confirmed (ran) | every copy of a period is decided together; any copy that fails sends the period to a read; the PDF is named first |
| 6 | both | high | The copied entry came from the period's report entry while the comparison picked the best-matching run, so recommendations from one run could be recorded against a file matching another | confirmed (ran) | report entries carry `archiveRun`; -Sync compares only with it, and without it records only when every run for the period makes the same recommendations |
| 7 | correctness | medium | Only an exact H2 "Recommendations" was protected (H3, a later H1, "Recommendation", numbered or bolded titles missed) | confirmed (ran) | a protected heading at any level, singular or plural, numbering and emphasis stripped, protects until the next heading at its level or above |
| 8 | correctness | medium | A data issue whose note the analyst cut stays open in the copied entry | refuted as a defect | cutting a note from the client copy does not fix the data; the cut is recorded as a correction (comment in New-FinalSentEntry) |
| 9 | security | high | A share link split by a line break, a tag (`<wbr>`) or an invisible character passed the shared pattern and reached the trail and -ExportNotes | confirmed (ran) | Test-LooseCredential (tags, whitespace and invisible characters removed first); added passages are dropped when the file carries a link anywhere; the entry and the whole output are checked before anything is written |
| 10 | security | medium | A `.cmd` pdftotext let a file name containing `&` run commands | confirmed (ran) | only a `.exe` is accepted; pdftotext reads a copy named `in.pdf` in a fresh temp folder, through ProcessStartInfo, with a 60 s limit |
| 11 | both | low | -Window 0 accepted; .docx read without a size limit; tracked deletions read as text; no-folder run exited 0; exit 1 after the trail was saved; gate hint dropped -ReportsDir | confirmed | each fixed (exit 2; 50 MB cap; `w:del` dropped; exit 3; checks before the write; hint carries the folder) |
| 12 | correctness | low | Dashboard text between narrative sections is logged as "added"; a word hyphenated across a PDF line break is re-joined with its hyphen | confirmed | kept: the first only adds words to a correction, the second only causes a needless read |

Found after the fold-in, on the live folders: a file whose period is uncertain (named month, other
range) was listed for a read even when its period was already on record; the uncertainty is now
checked after the on-record check.

## Verification

- `tests/Test-Context.ps1`: 117 passed (68 before this unit). Mutation checks: disabling the block
  comparison fails 17; ignoring `archiveRun` fails 4; (v1) disabling the protected check failed 8,
  removing emphasis folding failed 14.
- Live, on copies of the archive: Rentex November PDF recorded with `archiveRun` 2026-12-08-13-52-35
  (44 of 57 sentences, 8 cuts, 0 added; the three cuts made by hand earlier) and the gate passes;
  without `archiveRun` it goes to a read (three runs, different recommendations). Quincy Credit
  Union: nothing recorded, nothing to read, 2 older periods left alone.
- `bash tools/run-gates.sh` green (see the landing record).
