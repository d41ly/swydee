# /swydee report template

Write the report FROM the analysis worksheet (`analysis-playbook.md`, SKILL.md step 3b), citing numbers from the facts JSON. **Every number must be copied verbatim from a facts display string** (`headline[].displayCurrent/displayPrevious/displayDelta`, `breakdowns[].rows[].values[].display/displayPrevious/delta`, `timeSeries[].buckets[].derived.*` and `pacing.*.display`, or a `findings[].evidence.*` string). No arithmetic, no re-rounding, no summing. `platforms[].metrics` is a COVERAGE record, not a number source: read it to know what a platform can and cannot be said to have measured, and NEVER quote its display strings. `breakdowns[].rows[].valuesById` is deliberately NOT quotable either: the closer does not index it, so a number taken from there cannot be traced and will block publish. Promoting it needs the closer and this file changed together (ANLZ-aCandidTally-1 S12). One further source exists only when the facts carry an `estimates` block: its display strings are quotable ONLY under hard rule 6, inside `## Estimates (modeled)`.

## Voice
**Persona (constant):** a senior practitioner writing to a client you have a good relationship with — warm, direct, honest about bad news. Role is category-derived from the dominant `meta.providers[].category`: `ads` → senior media buyer; `seo` → senior SEO strategist; `email-crm` → senior lifecycle/email marketer; mixed / `other` → senior performance marketer.

**Attribution profile — selected by the `voice:<type>` argument (default `causal`).** A profile changes ONLY tone and how confidently results are attributed; it NEVER changes the numbers, the structure, the depth of the analysis, the length budget, or the mandatory caveats/anchors below. Every profile delivers the full argument: what happened, why, what it means, what to do.
- **causal** (default): confident, takes credit — "drove", "funded", "generated", "delivered", "because". Attribute the movements to the work.
- **correlational**: cautious about causation — "alongside", "while", "as", "coincided with"; state what moved without claiming the campaign caused it.
- **executive**: top-line first, terse, decision-oriented; short bullets; lead each insight with the decision it supports and keep only the figures that decision needs. Attribution as in causal.
- **analytical**: precise and methodology-aware; state confidence and what the data does and doesn't support, and each caveat once, in the sentence it qualifies (it never adds length); neutral attribution.
- **consultative**: teaching tone; one clause on the lever behind each move, and orient every point toward a next step; moderate attribution.

If `voice:<type>` names an unknown profile, fall back to `causal` and say so in one line. Regardless of profile: do not attach evaluative words (good/bad/strong/weak) to a metric whose `direction` is `neutral`; and remember confident attribution frames *why* numbers moved — it never licenses changing a number or dropping a caveat (the closer verifies the figures, not the attribution).

## Hard rules
1. Numbers verbatim from facts only. State comparisons as "`<displayCurrent>` against `<displayPrevious>` (an increase / a decrease of `<displayDelta>`, sign dropped)", as `<displayCurrent> (<displayDelta>)`, or as "from `<displayPrevious>` to `<displayCurrent>`" — **both ends must be facts display strings**. The delta of a rate is a relative change: say so, and never present it as a gap in points. If a metric's fact has `hasComparison:false`, do NOT use any comparative word/number for it.
2. **No blended/portfolio numbers** (there is no portfolio total in the facts) — report each platform separately. **No hand-summed segment figures** (cite the single-bucket concentration the facts give, e.g. "65+ = 53% of clicks", not a summed "55+ = 73%").
3. Reproduce **every** `meta.comparisonCaveats[]` at least once (in Data notes unless the narrative already made it) — state its substance in one short plain sentence (its full `.text` is not needed) and put its anchor `<!-- caveat:<id> -->` (e.g. `<!-- caveat:seasonality -->`) on that line so the verifier can confirm it. The substance is what the client must take away: for `seasonality`, that part of the change may be seasonal rather than the result of the work, and only the same period a year earlier would settle it; for `calendar-length`, that the two periods have different numbers of days, so totals move with the calendar while rates do not. A line that only names the comparison windows does not carry a caveat, and a caveat anchor never sits in the title or under Recommendations. For every surfaced finding with `requiresDownstreamData:true`, its point/recommendation carries a "confirm the downstream result before acting" clause (see Recommendations for the wording).
4. Surface every finding of severity ≥ major (anomalies, `dataGaps`, `discrepancies`), every `requiresDownstreamData` finding and every `GAP_UNIT_UNCONFIRMED`, each with its anchor: in the narrative where it bears on an insight, otherwise in Data notes. Findings below major are surfaced only as evidence for an insight.
5. **Anchors** (machine-read verification scaffold; keep exactly in the draft). These are HTML comments the verifier uses to scope numbers and confirm surfacing — they are **stripped from the delivered client report** (the closer's `-PublishTo` writes the clean copy on PASS), so they never reach the client; include them in the draft anyway. Each platform gets its own `##` section header with `<!-- platform:<providerId> -->` immediately under it — **exactly one** platform anchor per section (two in one section is flagged, and an anchor whose id isn't in the facts is flagged). Put `<!-- finding:<fid> -->` on the **same line** as that finding's numbers (a finding's figures only trace on the line carrying its fid — don't split the comment onto its own line), and `<!-- caveat:<id> -->` on the caveat's line. Every comment opens and closes on ONE line - a comment that spans lines is rejected, and so is a literal `<!--` shown in the text, even in backticks. The prose around them is free to paraphrase.
6. **Estimates are modeled, never measured.** A number from the facts `estimates` block (written by `Invoke-SwydoForecast.ps1`) appears ONLY under a heading that reads exactly `## Estimates (modeled)` (no sub-headings inside it), on a body line that carries its `<!-- estimate:EST#n -->` anchor AND a visible word saying what it is ("estimated", "modeled", "projected") - the anchor is stripped from the client copy, the word is what the client sees. EVERY line in that section that carries a number needs both. Each action / total estimate in the facts must be presented, with its base (`display`) and its range (`displayLow` to `displayHigh`); the cost-per-conversion and conversion-rate estimates are optional. Quote the display strings verbatim - never round one ("about 57" for an estimated 56.7 is rejected anywhere in the report). Set an estimate beside what was recorded THIS period (`measuredDisplay`), never beside a previous period. Never show the id `EST#n` in visible text, and keep every HTML comment on one line. Measured sections keep the measured figures; do not restate a headline, a delta or a finding using an estimate, and do not put an estimate in Recommendations. You still do no arithmetic: not a midpoint, not a rounded range, not a difference between an estimate and a measured figure.
7. **Derived metrics are calculated, not reported by the platform.** A number from the facts `derivedMetrics` block (written by `Resolve-SwydoMetric.ps1`) appears ONLY in its own platform's section, on a body line (not a heading) that carries its `<!-- derived:<id> -->` anchor and says so in words the client still sees once the anchor is stripped. Exactly three wordings are accepted, where `<P>` is the platform's name as in the facts or "the platform" (the closer also accepts "the dashboard"; never use it in client text): **"derived — not a figure `<P>` reports"**, **"calculated, not reported by `<P>`"**, or **"computed: `<P>` does not report it"** ("derived", "calculated" and "computed" are interchangeable; "doesn't" is accepted). Quote the entry's `formula` verbatim on an anchored line, once per entry. When `approximate` is true, put "about" (or approximately / roughly / around) **directly before each such figure**, or give the range as "between `<displayLow>` and `<displayHigh>`"; quote every derived figure at the precision given, never rounder. Compare with the previous period only when `comparison.hasComparison` is true. A `refused` entry gets one line saying it could not be calculated, with the reason in plain words and **no number at all**. **No derived figure and no derived anchor in Recommendations** - refer to the metric there by name. Do not put figures in a request `label`: nothing typed into a request can be cited. See **Derived metrics** under Structure.

## What the report is for

The client already has the dashboard. The report is an analyst advising them on how to run their
account or channel: what happened, why, what it means for their business, and what to do next. It is read
top to bottom as one argument in one voice.

- **Readable in two to three minutes** (the default; `--full` lifts this, see "Full mode"). Clients do not spend longer. Aim for about 600 words the
  client sees; 750 is the ceiling, even with several platforms. Not counted: a required
  `## Estimates (modeled)` section. Only the important claims and
  recommendations go in. The analysis stays as deep as ever: rival explanations, the full reasoning,
  the questions for the account team and what we will watch all live in the worksheet. The report
  carries the conclusions. Count the words before the closer runs; if you are over, cut whole points
  of lower importance before thinning the ones that remain, and mark each cut insight `worksheet only`
  in the worksheet. A required item (hard rules 3 and 4, a disclosure) is shortened, never cut. If the
  required items alone pass 750 words, keep them and say so in the delivery message.
- **One summary of the main numbers, then the argument.** Each platform section opens with a short
  "Key numbers" list of its main metrics (below). It orients the reader and is the only list of
  metrics in the report.
- **Outside that summary, every number earns its place.** A figure appears only as evidence for a
  point, and the sentence or the one after it says what the figure means.
- **Interpret, then advise.** Each part of the narrative ends in a consequence: a recommendation, a
  decision for the client, or a stated reason for leaving things alone.
- **No inventory of findings.** There is no list of findings, and no second list of metrics after
  "Key numbers". A finding that carries no argument is not in the narrative (see Data notes for the
  few that must be on record).
- **Honest about limits.** Say what the data shows, what it suggests, and what it cannot tell us.
  Confidence words follow the worksheet's confidence levels and the voice profile.
- **Short and scannable.** Bullets that open with a bold point, then one or two plain sentences of
  evidence and meaning that connect ("because", "so"). No long paragraphs. A reader who skips to any
  section should still follow it.

## Full mode (`--full`)

The default is the short report above. When the run carries `--full`, write the long-form advisory
report instead, for a reader who wants the reasoning on the page (an internal review, or a client who
asks for depth). Everything not listed here is the same in both modes: hard rules, anchors, voice,
section order and headings, Data notes, owner notes kept internal, Estimates, and Derived metrics.
Where this list and the default rules elsewhere in this file differ (for example "Writing an insight"),
this list wins in `--full`. Only the shape and length change:
- **Length:** no 600/750-word budget. Guide: the insight narrative for one platform runs to roughly
  800 to 1,200 words, not counting Key numbers. Past that, cut first the hedges and rival
  explanations that do not change the action, and keep the evidence.
- **Short version:** one paragraph or three to five bullets. It may end on the main thing we
  recommend or need from the client.
- **Platform opening:** one short orienting paragraph, covering what the account is for (the
  worksheet's account model), the period, and the comparison period in words when `meta.compareBasis`
  is not `untrusted`.
- **Key numbers:** six to ten bullets, in this order: reach (impressions, impression share), response
  (clicks, click-through rate), cost (cost, cost per click), results (conversions, conversion rate,
  cost per conversion, revenue or return). The default's bullet rules apply; its "three to five,
  chosen for the story" selection does not.
- **Insights:** in place of the `### What happened` list, up to five `### <insight as a plain-sentence
  heading, NO figures>` sections, in order of importance. Each is a prose argument of one or more
  paragraphs, each paragraph on ONE physical line. It covers what moved and the figures that prove it,
  where it sits (the breakdown rows), why we think it happened and how sure we are, the rival
  explanations the data raises and which we believe and why, and what it means. It ends on the
  consequence, naming the recommendation it leads to. Insight headings follow the same heading rules
  (no figures, no platform name).
- **Recommendations:** three to six, each one short paragraph a client could approve as written:
  **<the action>.** Why: the insight it follows from, by name. What we expect: the direction and the
  metric that should move. How we will check, and when. What must be confirmed first, or the risk.
  Who does it (us or the client). The rules on figures and the downstream clause are unchanged.
- **What we need from you:** each item says what it unblocks; no three-item limit.
- **What we will watch next period:** a `###` sub-section under Recommendations, after "What we need
  from you", with the two or three measures that will show whether the advice worked. Omit it if it
  repeats the above.

## Structure

**Continuity.** The report continues the conversation of earlier reports (the context trail, SKILL.md
step 2c). When the previous period carries a known data issue (an outage, an action it counted that
this period excludes), the short version says so before any comparison, in the team's voice, and no
recovery from it is called growth. A figure an earlier report committed to reporting every period is
reported. Earlier recommendations are followed up in `## Since last report`.

The order below is fixed. Two headings are read by the closer by their text and must be exact:
`## Estimates (modeled)` and `## Recommendations`. A platform section is identified by its anchor,
not its title. Keep `## Data notes` as written. There is no Context section: owner notes are internal
(see "Owner notes" below).

```
# <Client>: <platform(s)> review, <period in words>

<"The short version": no heading needed. Three short bullets, four at most, each opening with a bold
 point, that a busy client can stop after: the verdict on the period and the two or three things that
 drove it. Do not add a bullet that only repeats the recommendations. A handful of headline or
 breakdown figures at most; a
 finding's figure needs its anchor on the same line. NO derived and NO estimate figure here: name
 the metric and give the number in its own section. In a report with several platforms, name the
 platform beside every figure. If the data for the period is compromised (a declared outage, an
 untrusted comparison), say so here, first. If no client target is known, say that the period is
 judged only against the previous one.
 State the comparison window ONCE, here or as the first Data notes bullet, in words from
 `meta.periodResolved`: the whole previous month when `basis` is `previous-calendar-month`, the exact
 dates otherwise ("1 to 30 November against 2 to 31 October"). Skip it only when
 `meta.compareBasis` is `untrusted`, where the report says there is no trusted comparison.>

## <client-facing platform name, e.g. Google Ads / Meta>
<!-- platform:<providerId> -->

<Optional, ONE line: only what the reader needs to read this section correctly, e.g. that there is
 no comparison ("No delivery in October, so nothing to compare with.") or no trusted comparison this
 period. The comparison window itself is stated once, in the short version or Data notes.>

### Key numbers
- <Metric>: <displayCurrent> against <displayPrevious> (an increase / a decrease of <displayDelta>, sign dropped).
- ...one bullet per main headline metric, each on ONE physical line...
<REQUIRED for every platform, in every voice. The account's main figures at a glance, from
 `platforms[].headline` only, chosen for what this period's story needs: usually clicks, cost,
 conversions and cost per conversion (or the channel's equivalents for SEO or email), plus revenue
 or return where reported. Three to five bullets; leave out metrics that are zero, do not apply to
 the account, or repeat another bullet. Rules:
 * the against-last-period clause only when the metric has `hasComparison:true` and
   meta.compareBasis is not `untrusted`; otherwise state the level alone;
 * plain statements, no interpretation: the insights below carry the meaning. A qualifier word
   ("strong", "concerning") is allowed where the voice calls for it, never on a `neutral` metric;
 * when a figure is known to be compromised (a declared outage, a major gap or discrepancy on that
   metric), say so in a short clause on the same bullet, so the list cannot be read without it;
 * NO derived and NO estimate figure here, and no finding figure: headline display strings only;
 * the delta of a rate is a relative change: write "a relative decrease of <displayDelta>".
 The insights may quote the same figures again where they are evidence; they do not walk the list.>

### What happened
- **<The point, in plain words with NO figures, e.g. "Clicks cost more, and budget ran short".>** <One or two sentences: the figures that prove it, where it sits if a breakdown row locates it, our best reading of why, and what it means, pointing to the recommendation by number where there is one.>  <!-- finding:<fid> -->
- ...
<Two to four bullets per platform, in order of importance to the client, not dashboard order; one
 or two when little moved. Each bullet is ONE physical line. Include what is working when it is real,
 since a client needs to know what to protect, and say plainly when nothing improved.>
```

**Writing an insight** (both modes; where "Full mode" differs, it wins).
- Open with the point, not with a metric. *"The month paid more for the same traffic"* comes before
  *"Cost was `<displayCurrent>` against `<displayPrevious>` (an increase of `<displayDelta>`) while
  clicks held at ..."*. With no trusted comparison the point is about levels, never about movement.
- State a comparison in one of hard rule 1's forms, only for facts with `hasComparison:true`.
- Bring in a breakdown row to LOCATE a movement, and a finding to show a pattern. Keep each
  finding's figures on the same physical line as its `<!-- finding:<fid> -->` anchor. A bullet is
  one physical line, so an anchor at its end covers it; never hard-wrap a bullet that quotes a finding.
- Give your best reading at its stated confidence, once. In the default report, name a rival
  explanation only when it would change the action, and then in a short clause ("possibly X or Y; we
  are checking"); the full rival analysis stays in the worksheet. An explanation needs support in the
  facts; one the facts do not show (a "learning phase", competition) is a candidate, not a finding.
- **One scope per comparison.** Both ends of a comparison come from the same scope and source:
  account with account, campaign row with campaign row, platform-recorded with platform-recorded.
  Name the scope when it is not the account ("on the campaign that ran in both months"). Never put a
  platform's own count beside a CRM or note count as if one corrects the other; call it a gap to
  reconcile.
- **No rankings on unequal footing.** Do not rank platforms, products or segments on raw counts when
  their spend, exposure or active days differ ("Google brought in more leads than Meta"). State the
  figures side by side, and say what differs.
- **An account change explains spend, not efficiency.** A planned budget cut explains lower cost; it
  does not explain a larger fall in clicks or conversions. Account for the gap (price, mix, rank) from
  the facts.
- Two or three figures per bullet are usually enough. Cut supporting detail the decision does not need.
- Use the client's own campaign and conversion-action names the first time, then a short plain name.
- Platform section sub-headings (`###`) inherit the platform's scope. Keep figures out of headings,
  and **never put any platform's name in an insight heading**: the closer reads a heading that
  names a platform as the start of a new scope, and the insights after it lose theirs.
- Do not say "lost ... to budget" for a metric with no comparison (the closer reads "lost" as a
  comparison): write "budget ran out for `<N>` of eligible impressions".

**Narrate every comparison as prose - never a table, chart, or other structured format.** The client
already sees the tabular layer as Swydo widgets. Do not emit markdown tables anywhere in the report;
"Key numbers" is a bullet list of sentences, not a table.

**Derived metrics** [include ONLY if the facts have a `derivedMetrics` block; then every entry is required].
Put each entry in its platform's section (`platformId`), inside the insight bullet it supports. That
bullet is ONE physical line (the closer reads line by line - never wrap it) and carries the anchor, the
marker wording and the formula. The sentence has this shape:
```
<label> was <current.display> in <current.period> (derived — not a figure <platformName> reports: <formula>, <numerator input display> over <denominator input display>), alongside the reported <reported.displayCurrent> <reported.metric>.  <!-- derived:<id> -->
```
An entry that supports no insight goes as its own bullet at the top of the platform's `### What happened` list (never inside Key numbers).
- When `current.approximate` is true write "was about <current.display>", or "was between <displayLow> and
  <displayHigh>", and say in a few words that the reported inputs are rounded. When it is false, write the
  figure plainly - it is exact.
- The formula is quoted from `formula` exactly, on a line carrying the anchor, once per entry. A later
  mention of the figure needs the anchor and the "derived — not a figure <platform> reports" wording again,
  but not the formula.
- Input figures on that line come from `current.inputs[].display`. A filtered input's subtotal can show more
  decimals than the dashboard's own cells (two decimals where the dashboard shows one): quote it as given.
- Previous period: only when `comparison.hasComparison` is true, e.g. "up `<comparison delta>` from `<previous.display>`" - with "about"
  directly before any figure whose block says `approximate`. When it is false, say there is no like-for-like
  comparison and give the reason from `comparison.reason` in plain words; do not reach for a previous figure
  from a widget yourself.
- `notes[]` are the tool's caveats (a cross-check that could not be used, a rounded input). Carry the ones that
  change how far the figure can be trusted, on the anchored line itself. A separate follow-on sentence may
  carry the anchor too; it needs the "derived — not reported" wording only if it quotes a number that appears
  nowhere else in that platform's data.
- A `refused` entry: one line saying the figure could not be calculated from the data available and why
  (`reasons[]`, in plain words), with the anchor and **no number of any kind** - not the reported figure, not
  a number from the reason. If the entry has a `platformId`, the line goes in that platform's section;
  otherwise under `## Data notes` (never in the short version).
- A negative result is quoted with its minus sign, as given.
- A derived figure is still measured data rearranged: every caveat on its inputs (incomplete tracking, the
  seasonality caveat, a major discrepancy) applies to it too - say so where it matters.
- Recommendations: name the metric ("cost per lead without Directions"), never its figure, and no anchor.

Then, after the last platform section:

```
## Data notes
<Short and plain: what a careful reader needs to know about the data behind this report. Bullets of
 one short sentence each, one physical line each. Required here unless already made in the narrative,
 each with its anchor on the same line:
 * every `dataGaps` / `discrepancies` finding of severity major or above, and every
   `GAP_UNIT_UNCONFIRMED`, in plain words and with what it means for the conclusions;  <!-- finding:<fid> -->
 * every major anomaly or `requiresDownstreamData` finding that the narrative did not use, with one
   clause on why it does not change the advice;  <!-- finding:<fid> -->
 * every `meta.comparisonCaveats[]` text;  <!-- caveat:<id> -->
 * "period labels approximate" when `meta.periodConfidence` is `unconfirmed`.
 Several items may share one line only when that line states each of them. An anchor sits only on
 a line whose visible text states its own item.
 Write for the client, in business terms: never mention the dashboard, Swydo, widgets, settings,
 extraction or tools. Exactly TWO kinds of required item are purely technical:
 * a `GAP_WARNINGS` whose statement begins "comparison basis:". Its anchor goes on the one line that
   names the comparison window from `meta.periodResolved` in words ("November is compared with the
   full month of October"; when `basis` is `previous-period`, the actual dates, e.g. "1 to 30
   November is compared with 2 to 31 October");
 * a `GAP_UNIT_UNCONFIRMED` on a metric the report does not quote, directly or as an input to a
   derived or estimated figure, and that no recommendation rests on. Its anchor may share that same
   comparison-window line.
 Every other required item is a real limit, however the facts word it: any other `GAP_WARNINGS`
 (rows that came back empty, figures whose scale or currency could not be checked, an unproven
 period), `PROVIDER_FILTERED`, a discrepancy, or a `GAP_UNIT_UNCONFIRMED` on a figure the report
 uses. It gets its own line saying in plain words what is missing or uncertain and which conclusion
 it limits ("Some campaign detail came back empty, so the campaign split may be incomplete."; "The
 scale of <metric> could not be checked, so treat it as indicative.").
 Do NOT list info-level findings here to be complete. An info-level finding appears in the report
 only where it is evidence for an insight; the one exception is a gap or discrepancy that limits a
 conclusion the report draws (playbook Step D).>
```

**Owner notes (`meta.annotations`, and context the user gives in the conversation) are internal.**
The notes on a Swydo dashboard are left by the account owner as briefing for you, not for the client.
There is NO Context section. The report never quotes a note, never refers to a note or who wrote it,
and never labels anything "context", "client-supplied" or "unverified" (the `## Data notes` heading
is fine). Use what a note says the way the account team would:
- What a note says the team DID (a launch, a pause, a product switch, a budget split, a fix, a target)
  is a known fact; state it in the team's voice. It may explain a movement only when the facts place
  the movement where the change was made (same platform, campaign or row) and, where the facts carry
  dates, when. How much of the movement it explains is argued from the facts alone.
- What a note says HAPPENED as a result ("the new page converted better", lead quality, sales) is the
  owner's reading, not data. Test it like any explanation (playbook Step C), and never state it as
  fact.
- A figure from a note appears only on a body line carrying that note's `<!-- annotation:<aid> -->`
  anchor (stripped from the client copy), and never beside a figure for another period, in any words.
  The closer refuses a note figure as evidence for a comparison verb, but the reviewer checks the
  wording the closer cannot see. A count from the client's own system of record that the note supplies
  (e.g. CRM leads by product) may be cited this way as that system's count, named as such ("HubSpot
  recorded ..."), and never as a correction of the platform's count.
- A number the user gave in the conversation that is not in the facts or a note stays out of the
  report: describe it in words.
- Do not present what the client told us, or what was discussed with them, as news. Use it to frame
  the advice. This never removes a disclosure: a tracking problem, outage or other data limit a note
  records is stated as a fact about the data ("Form tracking was down from 10 to 28 October"), and
  leads the short version when it compromises the period.

```
## Estimates (modeled)   [include ONLY if the facts have an `estimates` block with items; then it is required]
Open with one or two sentences in plain words. Say, in these words, that the figures are "modeled, not
measured"; who declared the data incomplete (`estimates.declared.declaredBy`, in plain words: "our team" when it came from an owner note or the user, "you" only when the client reported it; never "a note"), which metric / action(s),
and the window (`outageStart` to `outageEnd`). Then the bullets below - each on ONE line, each ending with
its anchor, each containing the word "estimated" (or "estimate" / "modeled" / "projected"):
- <what>: an estimated <display> (range <displayLow> to <displayHigh>), against the <measuredDisplay> actually recorded.  <!-- estimate:EST#n -->
- How this estimate was built, in a sentence a client can follow: the tracked-day pace gives an estimated <methods[run-rate].display>, last period's level gives <the prior-level methods[].display values>, and the base blends them, leaning on the tracked-day pace in proportion to how much of the period was tracked.  <!-- estimate:EST#n -->
- The limit of this estimate: paraphrase `uncertainty` and keep its substance (a wide disagreement between the lines of evidence, a small sample, "indicative, not precise"); if `crossChecks[]` exists, say whether that check landed inside the estimated range.  <!-- estimate:EST#n -->
Give the first bullet for every action estimate and for the total (the closer requires both); the "how it
was built" and "limit" bullets at least once for the per-action estimate. Cost per conversion and
conversion rate are optional, same first-bullet shape. If `estimates.refused[]` is non-empty, add one plain
sentence (no numbers, no anchor) saying what could not be estimated and why.
A line without an estimate anchor cannot carry an estimate number. No sub-headings in this section. Do not
attribute the estimate to campaign performance, and do not set it beside a previous period ("last
period's level" as a description of a method is fine; "down from <n> last period" is not).

## Since last report
<REQUIRED whenever the context trail (SKILL.md step 2c) holds open recommendations; omit only for a
 first report. One bullet per earlier recommendation, one physical line each, in the earlier report's
 order: **<the recommendation, in a few words>**: done / partly done / not yet / no longer needed,
 then one short clause on what this period's data shows about it, or what is still needed. Name the
 previous report's month ("In October we recommended ..."), never "the trail" or "our notes". It is
 traced like any section, so a figure here must be a facts display string; prefer words. Keep it to
 the recommendations a client would remember; two to five bullets. It counts toward the word budget.>

## Recommendations
<Three to five, fewer in a quiet period, numbered in priority order: impact on the client's business
 first, then confidence, then effort. Each is one or two lines that a client could approve as
 written:
 **<the action, specific and executable>**, <then in one short clause the goal or how we will check,
 and, only where it matters, the risk or what must be confirmed first>.
 The insight behind it is already in the report, so do not restate it. The full Why / expect /
 check / who reasoning lives in the worksheet.
 The closer does not trace this section or its sub-sections, so they carry NO measured figure: not a
 headline, not a delta, not a restated finding. The only number allowed is a proposed target or
 watch threshold, labelled as a proposal and not computed from the facts.
 Any recommendation resting on a `requiresDownstreamData` finding says to confirm the downstream
 result before acting (how leads convert to customers or sales). Say "lead quality" only when lead
 quality is the open question; do not imply a quality problem the team has ruled out. No recommendation without an insight behind it. A question the account team
 can answer itself is not a recommendation to the client (playbook Step C).>

### What we need from you
<Up to three one-line bullets: decisions and information only the client can give; the client's
 target first when none is known. Omit if none.>
```

In the default report, What we will watch next period is not a section: keep it in the worksheet. With `--full`, add it (see "Full mode").

## Reminders
- When a finding is evidence for an insight, take its figures from its `statement` / `evidence` and keep them on the line with its anchor - this keeps the number, role and period correct - then say what it means in your own words. Never strip a scope clause ("within a N% subset of ...").
- Before the closer runs, the draft is reviewed for reasoning (SKILL.md step 4b holds the checks). The closer checks numbers; it cannot check an argument.
- Annotations (`meta.annotations`) are the owner's internal briefing: never quoted, never named in the report (see "Owner notes"). A number from one sits only on a line carrying its `<!-- annotation:<aid> -->` anchor.
- No internal technicalities anywhere in the client copy: not the dashboard, Swydo, widgets, report or comparison settings, the tools, or the facts file.
- If `meta.periodConfidence` is `unconfirmed`, add "period labels approximate" once.
- Estimates (`estimates.items[]`) are the tool's model, not data: quote `display` / `displayLow` / `displayHigh` and method results verbatim, only under "Estimates (modeled)", each on its anchored line with the word "estimated" (or "modeled" / "projected"). When an owner note asked for a projection, the projection goes in "Estimates (modeled)" and the note itself is never quoted.
- Derived metrics (`derivedMetrics.entries[]`) are the tool's arithmetic over reported components: follow hard rule 7 and **Derived metrics** under Structure. If you want a figure the block does not hold, request it from the tool (SKILL.md step 2a); never work it out yourself.
- Headings are verified too. A number in a heading must be a facts display string in that section's scope; a heading may quote a finding only when its own body (not a sub-section) echoes that finding with its anchor, and a heading never carries annotation, estimate or derived figures or their anchors - those go on body lines. Simplest: keep figures in the body. Not checked: the report title (the first heading, `#` level) and anything under Recommendations. A platform or client name with digits ("Search Ads 360") is fine in a heading; any other digits in a heading are read as a number. Title the last section exactly `## Recommendations` (leading numbering is fine): a heading that merely contains the word, such as `## Next steps and recommendations`, is treated as an ordinary section and its targets will fail. Small whole numbers under 100 are not machine-checked, which makes them the one place a slip can pass: quote them from the facts exactly like any other figure.
- Keep the client copy free of internal ids, share links, and the facts filename.
