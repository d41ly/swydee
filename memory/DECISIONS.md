# Decision index — swydee

One line per ratified decision, append-only across every family. Supersede with a new id and
a note; never rewrite a row. Detail lives under `builds/<slug>/`.

## extraction

- EXTR-aGovernedCanon-1 · extraction's ratified spec corpus moved out of `docs/specs/` into this tree at the 2026-08-04 governance readopt; the record itself is unchanged → [U8 period resolution](builds/aRelativePeriod/spec/2026-07-13-spec-aRelativePeriod-1.md)
- EXTR-aGovernedCanon-2 · unit ids `U<seq>[a|b]` are a FROZEN legacy era: cite them verbatim, never renumber them, and never mint a new one. New extraction decisions take `EXTR-<slug>-<seq>`. The two id spaces cannot collide, so both stay readable.
- EXTR-aPatientHarvest-1 · Ws-Recv abandoned its pending ReceiveAsync on a timed-out slice, so the extractor never saw Swydo's kind:3 RESOLVED/REJECTED verdict and blind-slept instead → [spec](builds/aPatientHarvest/spec/2026-08-04-spec-aPatientHarvest-1.md)
- EXTR-aStrictSchema-1 - Swydo dropped socketId from Widget.fields; PS 5.1 hid the 400 so every widget timed out. Query fixed; a validation error now ends the run with Swydo's message -> [spec](builds/aStrictSchema/spec/2026-10-06-spec-aStrictSchema-1.md)
- EXTR-aUniformLattice-1 - the previous-period column came from the dashboard's saved compare selector, unrecorded and volatile; the extractor now computes, passes and records the window -> [proven periods](builds/aUniformLattice/spec/2026-08-05-spec-EXTR-aUniformLattice-1.md)
- EXTR-aPrevPass-1 - a row present only in the previous period was invisible (Rentex lost 517 of 615.59 October conversions); the extractor now pulls the previous window itself and merges such rows into complete tables -> [spec](builds/aPrevPass/spec/2026-12-08-spec-aPrevPass-1.md)
- EXTR-aPrevPass-2 - a one-calendar-month report compares against the whole previous calendar month (proven, else same-length fallback); -Period YYYY-MM pins the month whatever the dashboard saved -> [spec](builds/aPrevPass/spec/2026-12-08-spec-aPrevPass-1.md)
- EXTR-aMatchedShape-1 - the previous pass called rows previous-only when the two pulls keyed them differently (QCU: a grouped October campaign cell); mis-keyed tables are now not checked, never guessed -> [spec](builds/aMatchedShape/spec/2026-12-08-spec-aMatchedShape-1.md)

## analysis

- ANLZ-aGovernedCanon-1 · analysis owns four ratified specs, moved into this tree at the 2026-08-04 readopt → [U6 canonical total](builds/aCanonicalTotal/spec/2026-07-07-spec-aCanonicalTotal-1.md)
- ANLZ-aGovernedCanon-2 · the rest → [U7a+U7b reconciliation](builds/aCrossWidget/spec/2026-07-07-spec-aCrossWidget-1.md)
- ANLZ-aGovernedCanon-4 · and the later pair → [U9 headline rank](builds/aHeadlineRank/spec/2026-07-13-spec-aHeadlineRank-1.md) · [U10 data-gap rules](builds/aGappedRanking/spec/2026-07-13-spec-aGappedRanking-1.md)
- ANLZ-aGovernedCanon-3 · the default single-report output stays byte-for-byte unchanged and every change is additive-in-facts. Sole exception: the reviewed, disclosed U9 flip-set waiver, which bumps `meta.canonicalVersion` 1->2 and discloses each flipped cell in-facts.
- ANLZ-aUniformLattice-1 · a uniform per-platform metric matrix is a five-phase program: it needs extractor identity and completeness keys that are fetched today then discarded → [layered uniform view](builds/aUniformLattice/spec/2026-08-04-spec-aUniformLattice-1.md)
- ANLZ-aUniformLattice-2 - P1 emits the identity and completeness keys the extractor already fetched and discarded; strictly additive, schemaVersion 3 -> [P1 spec](builds/aUniformLattice/spec/2026-08-04-spec-aUniformLattice-2.md)
- ANLZ-aUniformLattice-7 - an UNFILTERED report emitted a false force-surfaced PROVIDER_FILTERED major; a returned-empty-array collapses to $null, serializes as {} and reads as one filter entry -> [P1 spec](builds/aUniformLattice/spec/2026-08-04-spec-aUniformLattice-2.md)
- ANLZ-aUniformLattice-3 - P2 declares one aggregation class per metric and makes the basis hash single-source; four cited vetoes correct measured misclassifications -> [P2 spec](builds/aUniformLattice/spec/2026-08-04-spec-aUniformLattice-3.md)
- ANLZ-aUniformLattice-4 - P3 emits platforms[].metrics, a TOTAL map over every observed (platform, metric) pair, as a dark sibling of an untouched headline -> [P3 spec](builds/aUniformLattice/spec/2026-08-04-spec-aUniformLattice-4.md)
- ANLZ-aUniformLattice-5 - P4 makes the per-row layer addressable via P1's cellKey; reading by display name would have published a wrong number under the right id -> [P4 spec](builds/aUniformLattice/spec/2026-08-04-spec-aUniformLattice-5.md)
- ANLZ-aUniformLattice-6 - P5 gives GAP_NO_ACCOUNT_TOTAL the matrix's real per-metric reason while keeping membership headline-keyed; repointing membership was disproved in both directions -> [P5 spec](builds/aUniformLattice/spec/2026-08-04-spec-aUniformLattice-6.md)
- ANLZ-aUniformLattice-8 - valuesById duplicated every breakdown cell for 41% of the facts document and was read by nothing; it is now collisions-only -> [lean facts](builds/aUniformLattice/spec/2026-08-05-spec-aUniformLattice-8.md)
- ANLZ-aCandidTally-1 - every rule SELECTS a metric by id then READS its cell by display name; the two agree only when the id-selected metric is the first holder of that name -> [cell-key identity](builds/aCandidTally/spec/2026-08-05-spec-aCandidTally-1.md)
- ANLZ-aCandidTally-2 - a key-resolution change under an unchanged reduce moves the version marker of EVERY layer whose published values it changes; today that rule exists only as an inference from two negative statements
- ANLZ-aUniformLattice-9 · row findings name their cut and disclose their denominator against the computed platform total; no dedup rung → [detail](builds/aUniformLattice/spec/2026-08-05-spec-ANLZ-aUniformLattice-9.md)
- ANLZ-aUniformLattice-10 · the cross-widget discrepancy layer obeys the compare-suppression gate; it was the fourth `.compare` read and the only ungated one → [detail](builds/aUniformLattice/spec/2026-08-05-spec-ANLZ-aUniformLattice-10.md)
- ANLZ-aModeledGap-1 - a metric DECLARED incomplete gets a modeled estimate, never inferred and never mixed with measured figures; built on `main` before its spec at the owner's request -> [spec](builds/aModeledGap/spec/2026-11-12-spec-aModeledGap-1.md)
- ANLZ-aModeledGap-2 - the closer traces heading text and rejects comments that span lines; a small-count phrase rule was built, reviewed and withdrawn rather than shipped half-working -> [spec](builds/aModeledGap/spec/2026-11-12-spec-aModeledGap-2.md)
- ANLZ-aDerivedMetric-1 - a figure the dashboard does not report is computed by a tool from reported components; filtered values come only from reconciling breakdown rows, and request text is never citable -> [spec](builds/aDerivedMetric/spec/2026-11-12-spec-aDerivedMetric-1.md)
- ANLZ-aModeledGap-8 - one definition in `Split-Sections`: the title is the first heading when level 1; a Recommendations section is opened by a heading that STARTS with "Recommendation(s)" and includes its sub-sections -> [spec](builds/aModeledGap/spec/2026-11-12-spec-aModeledGap-3.md)
- ANLZ-aPrevPass-1 - previous-only rows carry no current figure or change (factsVersion 4->5) and raise ANOM_PREVIOUS_ONLY (major at >=5% of that table's previous total, scoped); shares never back a comparative claim in the closer -> [spec](builds/aPrevPass/spec/2026-12-08-spec-aPrevPass-1.md)

## trend

- TREND-aGovernedCanon-1 · the U1..U5 master spec, which also carries the authoritative UNITS INDEX, moved into this tree at the 2026-08-04 readopt → [master spec + units index](builds/aCanonicalClient/spec/2026-07-07-spec-aCanonicalClient-1.md)
- TREND-aGovernedCanon-2 · the units index stays the ledger for SHIPPED UNITS (`U<seq>` rows, Status SPEC -> shipped/DEFERRED). It is NOT the session ledger — that is `memory/project/in-flight/<tag>.md`. Two ledgers, two questions: what shipped, versus who is touching what right now.
- TREND-aGovernedCanon-3 · U7b is specced with U7a under analysis (the reconciliation rule family is analysis-side) even though it builds in `Analyze-SwydoTrend.ps1` → [U7a+U7b](builds/aCrossWidget/spec/2026-07-07-spec-aCrossWidget-1.md)

## orchestration

- ORCH-aGovernedCanon-1 · the report surface and its voice live in `skill/SKILL.md` + `skill/report-template.md`, which are also swydee's user-facing help. A user-facing change is not done until both reflect it.
- ORCH-aGovernedCanon-2 · client annotations render under an explicit "Context (unverified, client-supplied)" block and are cited ONLY as temporal co-occurrence, never as cause → [U3](builds/aCanonicalClient/spec/2026-07-07-spec-aCanonicalClient-1.md)
- ORCH-aUniformLattice-1 · the eight `Test-*.ps1` suites moved to `tests/`, `Run-Gates.ps1` to `tools/`; the three root spec docs stayed — ratified records cite them and the log is append-only → [detail](builds/aUniformLattice/spec/2026-08-05-spec-ORCH-aUniformLattice-1.md)
- ORCH-aUniformLattice-2 · SKILL.md documents all 59 parameters of the eight tools; a reverse check caught `-Platform` documented on a script that refuses one → [detail](builds/aUniformLattice/spec/2026-08-05-spec-ORCH-aUniformLattice-2.md)
- ORCH-aUniformLattice-3 · SKILL.md states the comparison contract: computed/untrusted/unknown, one payload, never inherited from the dashboard → [detail](builds/aUniformLattice/spec/2026-08-05-spec-ORCH-aUniformLattice-3.md)
- ORCH-aFlattenedLedger-1 · the memory tree flattened to memory-tree kit 2.2 and the authored in-flight ledger retired; work state is GENERATED now, never authored → [detail](builds/aFlattenedLedger/spec/2026-08-09-spec-aFlattenedLedger-1.md)
- ORCH-aFlattenedLedger-2 · supersedes TREND-aGovernedCanon-2's session-ledger half ONLY; its units-index half stands. Who-is-touching-what is the generated `LIVE.md`; the retired shard is preserved at [archive/ledger/a.md](archive/ledger/a.md).
- ORCH-aFlattenedLedger-3 · `kit-dogfood-parity.test.sh --render` is NEVER run here: it writes live → shipped, overwriting installed kit templates then reporting green → [review](builds/aFlattenedLedger/reviews/2026-08-10-review-aFlattenedLedger-1.md)
- ORCH-aLucidCounsel-1 · the report is advice, not an inventory: a worksheet (`skill/analysis-playbook.md`) precedes the draft, a reasoning review precedes the closer, only findings that carry the argument are written → [spec](builds/aLucidCounsel/spec/2026-11-12-spec-aLucidCounsel-1.md)
- ORCH-aLucidCounsel-1 rev-2 · build review (3 reviewers, 3 verifiers, 1 adjudicator) folded in before landing; landed with no default-OFF flag, a recorded deviation (instruction text only, owner asked for the default) → [review](builds/aLucidCounsel/reviews/2026-11-12-review-aLucidCounsel-2.md)
- ORCH-aLucidCounsel-1 rev-3 · owner correction: each platform section opens with a required "Key numbers" list of main headline metrics (as before the unit); it is the only metric list, the narrative stays argument-only → [spec](builds/aLucidCounsel/spec/2026-11-12-spec-aLucidCounsel-1.md)
- ORCH-aPrevPass-3 - a delivered report is recorded as final-sent by -Sync when its recommendations match swydee's archived run, cuts kept as a correction; anything else is left for a read -> [spec](builds/aPrevPass/spec/2026-12-08-spec-aPrevPass-3.md)
- ORCH-aPrevPass-1 - every report reads a per-client context trail (earlier recommendations, known data issues, corrections) behind a blocking gate that backfills it from delivered reports; owner notes never back a comparison -> [spec](builds/aPrevPass/spec/2026-12-08-spec-aPrevPass-2.md)

