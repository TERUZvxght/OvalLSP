# Task 024: Deferred review findings

Findings from independent review that were deliberately **not** fixed in
the change set they were found in, because fixing them would have widened
that change set beyond what its own goal required.

**This is the single place deferred findings are collected.**
[`024-deferred-review-findings-resolved.md`](024-deferred-review-findings-resolved.md)
is the other half of *this* register and not a second one — resolving an
entry moves it there, the index below carries both, and
`DeferredFindings.register` is what every check reads. `024.R9` and the
measurement behind the split are in the archive's own header. Do not open
a third file, and do not scatter `TODO` comments through the source for
them — an item that is worth deferring is worth being findable in one
place. Append new entries here; remove an entry only when it is actually
fixed, and say in the fixing commit which entry it closes.

Each entry states the symptom, who it affects, how to reproduce it, and a
proposed direction. Nothing here is a shipping blocker; every item was
triaged as such by the reviewer that raised it.

Every entry opens with a fenced `yaml` block, directly under its
heading, and that block is the entry's status — the prose beneath it adds
narrative and does not restate it:

```yaml
status: open        # open | fixed | done. Anything else reads as open.
kind: defect        # defect | roadmap | friction. See below.
released-in: 0.1.14 # only on a resolved entry
user-visible: yes   # on an open defect: does a user see this?
target: 0.2.4       # optional on an open entry: the release its fix is routed to
```

**`kind`** is one of three. **`defect`** is a fault in what the product
answers. **`roadmap`** is a plan, not a fault. **`friction`** is
something that made *working in this repository* harder — a document that
misled, a name that had to be looked up twice, a step whose order was not
obvious, a check whose failure did not say what to do. It is a first-class
kind rather than a `defect` with `user-visible: no` because the two are
triaged differently and by different people: a user never meets friction,
and only somebody working here can report it.

**Anyone may raise one — planner, implementer or reviewer — and raising
one without recording it is not allowed.** A finding that is mentioned in
a message and not written down here is lost at the next compaction, which
is how `024.109`'s two unnamed examples were lost and how `024.122`'s own
first count survived a release. If it was worth saying, it is worth an
entry; an entry costs four lines.

A friction entry needs no `user-visible` half — it is `user-visible: no`
with a note, like any other entry a user does not meet.

An open defect with `user-visible: yes` must be cited by number in
`docs/KNOWN_LIMITATIONS.md` **and** `.ja.md`, so a finding recorded here
reaches the people it affects. An entry with no user-visible half says
`user-visible: no` and a `user-visible-note` giving the reason.
`core/spec/meta/deferred_findings_spec.rb` checks all of that, and fails
on an entry whose heading carries no block rather than skipping it.

The block exists because the previous attempt at this check parsed the
file's *prose* and had to be rolled back — 024.25 records why, and this
format is the direction that entry recommended.

**One entry states one defect, with one Area and one reproduction.**
`024.90` held nine, under one `user-visible: yes` and one anchor — and
that anchor documented seven of them, so two live defects were documented
nowhere while the guard read green. A number cited once covers everything
filed under it, which is why nine cannot share one. Not machine-checked:
a rule counting bullets would be guessing at intent.

A resolved entry is deleted once nothing in the tree cites it. It is
**not** deleted while source or spec comments still name it by number:
those comments say "this is the way it is because of 024.N", and the
number is the only way to reach the reason. Every resolved entry below
was checked against a repo-wide grep and is cited — 024.1 from
`server_views_spec.rb` and `local_inferencer_spec.rb`, 024.6 from
`cold_indexer_spec.rb`, 024.8 from `coreProcess.ts` and its unit test,
024.10 from `extension.ts`, `clientTeardown.ts` and
`clientErrorNotifications.ts`, 024.R5 from fifteen places including
`ancestry_registry.rb`, which says its measurements "are recorded in
024.R5".

The legend previously promised deletion "at the next release" with no
such exception, and four entries — fixed in 0.1.10, so due for deletion
in 0.1.11 — then sat a release past that deadline because deleting them
would have broken live references. Round 5 of the
0.1.12 review reported the entries as stale; the deadline was the part
that was wrong. Run the grep before deleting, not the calendar.

**`024.61` does not exist.** The 0.2.4-bound branch's round 37 renumbered
two entries that had both landed as `024.60`, and the number it vacated
was never reused. The guard below rejects a duplicate and says nothing
about a gap, deliberately: numbers are cited from source and specs, so
reusing a vacated one is the dangerous move and leaving a hole is the
safe one. Take the next number after the highest, never the first free
one. In this unified register the gap exists for the same reason, and the
numbering continues after the highest number *either* line has used.
`024.64` and `024.65` were the reserved pair while the two lines were
apart; they are here now, with the rest of that branch's entries, and
the hole at `024.61` stays a hole.

**`024.70` does not exist either**, for a different reason and under
the same rule. It was written during 0.2.3's pre-publish gate,
claiming the packaging step's native-extension path warning could not
see a Homebrew-built VSIX — and withdrawn the same session, because
the warning does see it and had already said so. The claim came from
re-running the gate's own `grep` in a shell where the name resolves to
a `ugrep` wrapper that skips binary files without `-a`; the gate gets
`/usr/bin/grep`, which does not. `028`'s "A second finding that was the
measurement, not the tree" records it, because a withdrawn finding is
worth as much as a kept one when the thing it caught was the method.
The number stays vacant.

**The two lines are one register again.** Entries `024.51`–`024.54`,
`024.57`, `024.58`, `024.64` and `024.65` were written on the branch
that carried 0.2.4's engine thread and are merged in here unchanged,
with that thread, by 0.2.4's `M-1`. That branch's own `024.49` — the red
toast 0.2.1 removed still being shown from `compareVersionInfo` — held a
number this register had already spent on something else, so it is
**`024.72`** here, per the rule three paragraphs up: the next number
after the highest, never a free or vacated one. Five source and spec
comments in `vscode/src` cite it and were renumbered with it — found by
grepping rather than assumed, which is the point of the rule that says an
entry is not deleted or renumbered while the tree still names it.

Entries numbered `024.R*` are roadmap items rather than defects: work
that is understood, deliberately not scheduled for the current release,
and too large to fold into one. They live here rather than in a separate
roadmap file for the same reason everything else does — one place.

---

## Retired numbers

**342 entries below** <!-- measured: register-entries = 342 -->,
counted by `core/spec/meta/measured_claims_spec.rb` rather than by hand.
The marker lives here rather than in the Index, which
`scripts/reindex_findings.rb` regenerates and would strip it from.


An entry is deleted once nothing in the tree still cites it, and the
legend says to grep before deleting rather than going by the calendar.
That grep was skipped, repeatedly: **25 citations across source
comments, spec comments, the VS Code extension, a task record and both
changelogs point at numbers that are not here** — `024.67` recorded seven
of them and undercounted by eighteen.

The first version of the guard that replaced the grep undercounted too:
it scanned `core/lib`, `core/spec`, `vscode/src` and `docs`, and missed
both changelogs — which `024.67`'s own **Area** list names. A review
round ran the guard's logic over the files it could not see and found
`024.5` cited in both, unrecovered, in the same sentence as three numbers
the table did have. The scan now covers every tracked text file.

A pointer to a reason is worth having, so the numbers resolve again,
here. Each names what the entry said; the reason itself is in the
comment that cites it, which is where a reader is standing.

| # | what it recorded |
|---|---|
| `024.2` | `Hash.new` / `Set.new` hover as `Hash[Unknown]` / `Set[Unknown]` |
| `024.3` | an `untyped` RBS singleton signature still shadows source resolution |
| `024.4` | `BeforeActionFinder#record` mutates the Prism AST in place |
| `024.5` | `Server#index_references` is dead |
| `024.7` | `rootIdentity`'s refresh assignment cannot affect any decision |
| `024.9` | a forced crash popup can still appear for deliberate stops |
| `024.12` | a hash literal and `Hash.new` still render differently |
| `024.61` | nothing — vacated by the renumber described above and never reused. A row here rather than prose alone, because the citation guard now reads this file too (`024.183`) and the paragraphs explaining the hole cite the number they explain |
| `024.70` | withdrawn, not fixed — the packaged-VSIX path warning was not blind; the re-run that "disproved" it went through a `ugrep` wrapper that skips binary files without `-a`. See CLAUDE.md's "A tool with the right name is not necessarily the tool under test" |

`core/spec/meta/measured_claims_spec.rb` checks that every `024.N` cited
anywhere in the tree resolves either to an entry below or to a row here,
so the next deletion cannot leave a dangling pointer whether or not
anyone remembers to grep.

---

## Index

**Generated from the entries below; do not hand-edit.** Regenerate with
`ruby scripts/reindex_findings.rb`, which `core/spec/meta/deferred_findings_spec.rb`
checks is current. It exists because answering "is this known?" used to mean
reading four thousand lines in no particular order — 25 of 72 entries were out
of numeric sequence. Findability is what makes a record worth keeping; a record
nobody can search is the recording habit without the benefit.

| # | status | release | what it is |
|---|---|---|---|
| [`024.1`](024-deferred-review-findings-resolved.md#0241-duplicate-unused-implementation-of-the-controller-callback-chain) | fixed | 0.1.10 | Duplicate, unused implementation of the controller callback chain |
| [`024.6`](024-deferred-review-findings-resolved.md#0246-the-seen-uris-spec-s-comment-overclaims) | fixed | 0.1.10 | The `seen_uris` spec's comment overclaims |
| [`024.8`](024-deferred-review-findings-resolved.md#0248-ownership-retirement-on-exited-known-size-0-is-unpinned) | fixed | 0.1.10 | Ownership retirement on `exited() && known.size === 0` is unpinned |
| [`024.10`](024-deferred-review-findings-resolved.md#02410-four-extension-ts-behaviours-cannot-be-unit-tested) | fixed | 0.1.10 | Four `extension.ts` behaviours cannot be unit-tested |
| [`024.13`](024-deferred-review-findings-resolved.md#02413-a-reopened-core-class-looks-closed-in-both-directions) | fixed | 1.0.0 | A reopened core class looks closed, in both directions |
| [`024.14`](024-deferred-review-findings-resolved.md#02414-workspace-wide-diagnostics-do-not-fire-against-the-real-rails-fixture) | fixed | 0.2.1 | Workspace-wide diagnostics do not fire against the real Rails fixture |
| [`024.15`](024-deferred-review-findings-resolved.md#02415-the-index-s-answers-depend-on-which-file-was-edited-last) | fixed | 0.1.13 | The index's answers depend on which file was edited last |
| [`024.16`](024-deferred-review-findings-resolved.md#02416-the-capability-e2e-suite-can-skip-in-full-while-ci-stays-green) | fixed | 0.1.13 | The capability E2E suite can skip in full while CI stays green |
| [`024.17`](024-deferred-review-findings-resolved.md#02417-vscode-src-extension-ts-is-covered-by-no-test-that-runs-anywhere) | fixed | 0.1.13 | `vscode/src/extension.ts` is covered by no test that runs anywhere |
| [`024.18`](024-deferred-review-findings-resolved.md#02418-the-unassigned-ivar-check-cannot-enumerate-what-it-needs-to) | fixed | 1.0.0 | The unassigned-`@ivar` check cannot enumerate what it needs to |
| [`024.19`](024-deferred-review-findings-resolved.md#02419-the-argument-type-check-judges-against-a-class-the-receiver-is-not) | fixed | 1.0.0 | The argument-type check judges against a class the receiver is not |
| [`024.20`](024-deferred-review-findings-resolved.md#02420-contains-treats-an-exclusive-end-offset-as-inclusive) | fixed | 1.0.0 | `contains?` treats an exclusive end offset as inclusive |
| [`024.21`](024-deferred-review-findings-resolved.md#02421-a-qualified-constant-is-coloured-half-one-way-half-the-other) | fixed | 0.2.15 | A qualified constant is coloured half one way, half the other |
| [`024.22`](024-deferred-review-findings-resolved.md#02422-the-unassigned-ivar-check-is-silent-in-an-application-rails-new-produces) | fixed | 1.0.0 | The unassigned-`@ivar` check is silent in an application `rails new`… |
| [`024.23`](024-deferred-review-findings-resolved.md#02423-the-singleton-chain-did-not-model-class-module) | fixed | 0.1.14 | The singleton chain did not model `Class`/`Module` |
| [`024.24`](024-deferred-review-findings-resolved.md#02424-every-path-url-call-is-a-missing-route-when-no-routes-are-loaded) | fixed | 0.2.0 | Every `*_path`/`*_url` call is a missing route when no routes are lo… |
| [`024.25`](024-deferred-review-findings-resolved.md#02425-a-markdown-parsing-spec-is-the-wrong-shape-for-these-two-documents-must-agree) | fixed | 0.2.12 | A Markdown-parsing spec is the wrong shape for "these two documents … |
| [`024.26`](024-deferred-review-findings-resolved.md#02426-a-workspace-def-object-foo-is-reachable-from-every-class-in-ruby-and-from-none-here) | fixed | 0.2.12 | A workspace `def Object.foo` is reachable from every class in Ruby a… |
| [`024.27`](024-deferred-review-findings-resolved.md#02427-documentsymbol-lists-one-outline-entry-per-name-a-macro-declares) | fixed | 0.2.16 | `documentSymbol` lists one outline entry per name a macro declares |
| [`024.28`](#02428-rename-refuses-on-a-macro-declared-method-rather-than-editing-it) | open | 1.0.0 | Rename refuses on a macro-declared method rather than editing it |
| [`024.29`](024-deferred-review-findings-resolved.md#02429-two-features-were-written-for-0-1-15-and-cut-from-it) | done | 0.2.16 | Two features were written for 0.1.15 and cut from it |
| [`024.30`](024-deferred-review-findings-resolved.md#02430-0-1-15-s-hunk-sweep-three-hunks-that-cannot-be-pinned-and-why) | fixed | 0.2.12 | 0.1.15's hunk sweep: three hunks that cannot be pinned, and why |
| [`024.31`](024-deferred-review-findings-resolved.md#02431-a-declaration-written-inside-a-block-has-no-owner-this-parser-can-name) | fixed | 0.2.13 | A declaration written inside a block has no owner this parser can na… |
| [`024.32`](024-deferred-review-findings-resolved.md#02432-def-foo-bar-is-recorded-as-an-instance-method-so-both-answers-are-inverted) | fixed | 0.2.13 | `def Foo.bar` is recorded as an instance method, so both answers are… |
| [`024.33`](024-deferred-review-findings-resolved.md#02433-k-instance-eval-attr-accessor-x-is-reported-k-class-eval-is-not) | fixed | 0.2.13 | `K.instance_eval { attr_accessor :x }` is reported; `K.class_eval` i… |
| [`024.34`](024-deferred-review-findings-resolved.md#02434-attr-inside-a-def-inside-class-self-is-kinded-singleton) | fixed | 0.2.13 | `attr_*` inside a `def` inside `class << self` is kinded singleton |
| [`024.35`](024-deferred-review-findings-resolved.md#02435-a-class-that-includes-a-module-the-workspace-cannot-resolve-still-reads-as-closed) | done | 0.2.18 | A class that includes a module the workspace cannot resolve still re… |
| [`024.36`](024-deferred-review-findings-resolved.md#02436-instructing-a-reviewer-narrowed-what-it-could-find-and-a-control-run-proved-it) | fixed | 0.1.15 | Instructing a reviewer narrowed what it could find, and a control ru… |
| [`024.37`](024-deferred-review-findings-resolved.md#02437-the-argument-type-check-reports-nothing-on-measured-real-ruby) | fixed | 1.0.0 | The argument-type check reports nothing on measured real Ruby |
| [`024.38`](#02438-scope-at-copies-the-whole-environment-once-per-descent-step) | open | 1.0.0 | `scope_at` copies the whole environment once per descent step |
| [`024.39`](#02439-localinferencer-keeps-per-request-state-and-0-2-0-gave-it-a-second-thread) | open | 1.0.0 | `LocalInferencer` keeps per-request state, and 0.2.0 gave it a secon… |
| [`024.40`](024-deferred-review-findings-resolved.md#02440-every-argument-count-report-on-the-measurement-corpus-is-false) | fixed | 0.2.15 | Every `argument-count` report on the measurement corpus is false |
| [`024.41`](024-deferred-review-findings-resolved.md#02441-typing-a-reports-a-method-on-the-next-line) | fixed | 0.2.18 | Typing a `.` reports a method on the *next* line |
| [`024.42`](024-deferred-review-findings-resolved.md#02442-a-signature-label-leaks-the-method-s-own-type-variable) | fixed | 1.0.0 | A signature label leaks the method's own type variable |
| [`024.43`](024-deferred-review-findings-resolved.md#02443-signature-help-answers-nothing-for-a-receiverless-stdlib-call) | fixed | 0.2.16 | Signature help answers nothing for a receiverless stdlib call |
| [`024.44`](024-deferred-review-findings-resolved.md#02444-a-partial-s-local-is-not-resolved-and-c11-s-stated-basis-names-it) | fixed | 1.0.0 | A partial's local is not resolved, and C11's stated basis names it |
| [`024.45`](#02445-re-analysis-after-a-keystroke-is-seconds-on-a-large-file-against-a-stated-300-ms) | open | 1.0.0 | Re-analysis after a keystroke is seconds on a large file, against a … |
| [`024.46`](024-deferred-review-findings-resolved.md#02446-typing-self-cost-55-false-diagnostics-and-was-rolled-back) | fixed | 0.2.1 | Typing `self` cost 55 false diagnostics and was rolled back |
| [`024.47`](024-deferred-review-findings-resolved.md#02447-a-namespaced-class-named-after-a-core-class-loses-its-diagnostics-and-the-readers-disagree-about-a-shadowed-literal) | fixed | 1.0.0 | A namespaced class named after a core class loses its diagnostics, a… |
| [`024.48`](024-deferred-review-findings-resolved.md#02448-the-measurement-tool-ran-an-engine-the-server-never-runs) | fixed | 0.2.1 | The measurement tool ran an engine the server never runs |
| [`024.49`](024-deferred-review-findings-resolved.md#02449-a-release-record-kept-asserting-durations-it-could-not-witness-ending) | fixed | 0.2.3 | A release record kept asserting durations it could not witness ending |
| [`024.50`](024-deferred-review-findings-resolved.md#02450-the-marketplace-description-promises-the-behaviour-0-2-1-removed) | fixed | 0.2.3 | The Marketplace description promises the behaviour 0.2.1 removed |
| [`024.51`](024-deferred-review-findings-resolved.md#02451-the-first-launch-after-an-upgrade-blocks-while-it-sweeps-the-old-cache) | fixed | 0.2.2 | The first launch after an upgrade blocks while it sweeps the old cac… |
| [`024.52`](024-deferred-review-findings-resolved.md#02452-a-publish-could-outlive-the-document-it-was-about-folded-into-024-56) | fixed | reverted | A publish could outlive the document it was about — folded into `024… |
| [`024.53`](024-deferred-review-findings-resolved.md#02453-the-absent-workspace-grace-measured-the-wrong-clock) | fixed | 0.2.2 | The absent-workspace grace measured the wrong clock |
| [`024.54`](024-deferred-review-findings-resolved.md#02454-an-edit-that-changed-nothing-discarded-the-edit-before-it) | fixed | reverted | An edit that changed nothing discarded the edit before it |
| [`024.55`](024-deferred-review-findings-resolved.md#02455-a-version-mismatch-is-reported-and-then-ignored) | fixed | 0.2.12 | A version mismatch is reported and then ignored |
| [`024.56`](024-deferred-review-findings-resolved.md#02456-a-publish-can-land-after-the-panel-has-been-cleared-and-after-a-newer-one) | fixed | 0.2.7 | A publish can land after the panel has been cleared, and after a new… |
| [`024.57`](024-deferred-review-findings-resolved.md#02457-the-debounce-and-why-it-was-rolled-back) | fixed | 0.2.18 | The debounce, and why it was rolled back |
| [`024.58`](024-deferred-review-findings-resolved.md#02458-bin-ovallsp-loaded-every-abi-s-vendored-gems-not-the-running-one-s) | fixed | 0.2.2 | `bin/ovallsp` loaded every ABI's vendored gems, not the running one's |
| [`024.59`](024-deferred-review-findings-resolved.md#02459-the-guard-against-a-stale-example-count-could-not-run) | fixed | 0.2.3 | The guard against a stale example count could not run |
| [`024.60`](024-deferred-review-findings-resolved.md#02460-four-test-fixtures-raced-macos-first-execution-scan) | fixed | 0.2.3 | Four test fixtures raced macOS' first-execution scan |
| [`024.62`](#02462-two-per-file-stores-are-separated-by-nothing-but-their-payload) | open | 1.0.0 | Two per-file stores are separated by nothing but their payload |
| [`024.63`](024-deferred-review-findings-resolved.md#02463-the-dispatch-layer-owns-view-inference-and-it-has-broken-the-query-layer-s-one-guarantee-twice) | fixed | 0.2.16 | The dispatch layer owns view inference, and it has broken the query … |
| [`024.64`](024-deferred-review-findings-resolved.md#02464-three-rounds-on-extension-ts-s-wiring-and-the-countermeasure-was-aimed-at-the-symptom) | fixed | 0.2.12 | Three rounds on `extension.ts`'s wiring, and the countermeasure was … |
| [`024.65`](024-deferred-review-findings-resolved.md#02465-a-different-ruby-engine-produces-two-error-toasts-where-it-produced-one) | fixed | 0.2.3 | A different Ruby engine produces two error toasts where it produced … |
| [`024.66`](024-deferred-review-findings-resolved.md#02466-a-marketing-card-kept-carrying-claims-about-what-an-error-s-text-says) | fixed | 0.2.3 | A marketing card kept carrying claims about what an error's text says |
| [`024.67`](024-deferred-review-findings-resolved.md#02467-seven-register-numbers-are-cited-from-the-tree-and-resolve-to-nothing) | fixed | 0.3.0 | Seven register numbers are cited from the tree and resolve to nothing |
| [`024.68`](024-deferred-review-findings-resolved.md#02468-three-rounds-of-guards-on-a-hand-rolled-grammar-each-blind-one-assumption-deeper) | fixed | 0.2.12 | Three rounds of guards on a hand-rolled grammar, each blind one assu… |
| [`024.69`](024-deferred-review-findings-resolved.md#02469-the-two-suites-that-drive-a-real-editor-are-run-by-nobody-but-the-maintainer) | fixed | 0.2.12 | The two suites that drive a real editor are run by nobody but the ma… |
| [`024.71`](#02471-one-mutable-rails-fixture-is-shared-by-every-worker-so-the-suite-cannot-be-parallelised) | open | 1.0.0 | One mutable Rails fixture is shared by every worker, so the suite ca… |
| [`024.72`](024-deferred-review-findings-resolved.md#02472-the-red-toast-0-2-1-removed-is-still-shown-from-the-other-code-path) | fixed | 0.2.2 | The red toast 0.2.1 removed is still shown, from the other code path |
| [`024.73`](024-deferred-review-findings-resolved.md#02473-the-fork-boundary-is-undone-by-marshal-load-in-the-parent) | fixed | 0.2.6 | The fork boundary is undone by `Marshal.load` in the parent |
| [`024.74`](024-deferred-review-findings-resolved.md#02474-the-trust-gate-stands-in-front-of-callers-not-in-front-of-what-executes) | fixed | 0.2.16 | The trust gate stands in front of callers, not in front of what exec… |
| [`024.75`](024-deferred-review-findings-resolved.md#02475-a-documented-field-selects-nothing) | fixed | 0.2.12 | A documented field selects nothing |
| [`024.76`](024-deferred-review-findings-resolved.md#02476-fifty-four-unknown-method-reports-over-real-gem-source-and-all-of-them-false) | fixed | 1.0.0 | Fifty-four `unknown-method` reports over real gem source, and all of… |
| [`024.77`](024-deferred-review-findings-resolved.md#02477-a-call-to-a-method-that-does-not-exist-is-missed-through-a-relation) | fixed | 0.2.15 | A call to a method that does not exist is missed through a relation |
| [`024.78`](024-deferred-review-findings-resolved.md#02478-completion-did-not-get-the-fix-hover-and-diagnostics-did) | fixed | 0.2.6 | Completion did not get the fix hover and diagnostics did |
| [`024.79`](024-deferred-review-findings-resolved.md#02479-model-first-completes-to-nothing) | fixed | 0.2.6 | `Model.first` completes to nothing |
| [`024.80`](024-deferred-review-findings-resolved.md#02480-an-unresolved-hierarchy-edge-is-expressible-as-a-method-owner) | fixed | 0.2.12 | An unresolved hierarchy edge is expressible as a method owner |
| [`024.81`](024-deferred-review-findings-resolved.md#02481-an-ancestor-reference-carries-no-lexical-context-so-an-ambiguous-name-is-picked-rather-than-resolved) | fixed | 0.2.12 | An ancestor reference carries no lexical context, so an ambiguous na… |
| [`024.82`](024-deferred-review-findings-resolved.md#02482-foo-class-new-bar-is-not-a-type-the-index-knows) | fixed | 0.2.15 | `Foo = Class.new(Bar)` is not a type the index knows |
| [`024.83`](024-deferred-review-findings-resolved.md#02483-the-undefined-method-check-is-loudest-exactly-where-no-runtime-agent-can-answer) | fixed | 1.0.0 | The undefined-method check is loudest exactly where no Runtime Agent… |
| [`024.84`](024-deferred-review-findings-resolved.md#02484-a-constant-is-typed-as-a-class-object-whatever-it-holds) | fixed | 0.2.18 | A constant is typed as a class object whatever it holds |
| [`024.85`](024-deferred-review-findings-resolved.md#02485-self-completes-nothing) | fixed | 0.2.16 | `self.` completes nothing |
| [`024.86`](024-deferred-review-findings-resolved.md#02486-an-ivar-assigned-in-another-method-has-no-type-except-in-the-view) | fixed | 0.3.0 | An ivar assigned in another method has no type, except in the view |
| [`024.87`](024-deferred-review-findings-resolved.md#02487-a-relation-stops-being-a-relation-after-one-hop) | fixed | 0.3.0 | A relation stops being a relation after one hop |
| [`024.88`](024-deferred-review-findings-resolved.md#02488-completion-unions-a-union-s-members-the-diagnostic-intersects-them) | fixed | 1.0.0 | Completion unions a union's members; the diagnostic intersects them |
| [`024.89`](024-deferred-review-findings-resolved.md#02489-signature-help-strips-the-parameter-kinds-and-never-advances) | fixed | 0.2.15 | Signature help strips the parameter kinds and never advances |
| [`024.90`](024-deferred-review-findings-resolved.md#02490-smaller-answers-a-review-round-measured) | fixed | 0.2.14 | Smaller answers a review round measured |
| [`024.91`](024-deferred-review-findings-resolved.md#02491-the-undefined-method-check-reports-on-ordinary-ruby-it-cannot-read-split-and-re-measured) | done | 0.2.16 | The undefined-method check reports on ordinary Ruby it cannot read —… |
| [`024.92`](024-deferred-review-findings-resolved.md#02492-a-plugin-chooses-how-much-memory-the-parent-allocates) | fixed | 0.2.6 | A plugin chooses how much memory the parent allocates |
| [`024.93`](024-deferred-review-findings-resolved.md#02493-process-kill-sig-0-signals-the-caller-s-own-process-group) | fixed | 0.2.6 | `Process.kill(sig, 0)` signals the caller's own process group |
| [`024.94`](024-deferred-review-findings-resolved.md#02494-a-windows-workspace-could-have-its-own-ruby-exe-run-before-it-is-trusted) | fixed | 0.2.6 | A Windows workspace could have its own `ruby.exe` run before it is t… |
| [`024.95`](024-deferred-review-findings-resolved.md#02495-a-deep-enough-file-ended-the-session-and-three-rescues-did-not-catch-it) | fixed | 0.2.6 | A deep enough file ended the session, and three rescues did not catc… |
| [`024.96`](024-deferred-review-findings-resolved.md#02496-every-malformed-lsp-frame-ended-the-process) | fixed | 0.2.6 | Every malformed LSP frame ended the process |
| [`024.97`](024-deferred-review-findings-resolved.md#02497-a-later-pass-at-the-same-version-overwrites-a-corrected-answer) | fixed | 0.2.12 | A later pass at the same version overwrites a corrected answer |
| [`024.98`](024-deferred-review-findings-resolved.md#02498-a-workspace-opened-through-a-symlink-shows-every-file-twice-and-one-copy-can-never-be-cleared) | fixed | 0.2.8 | A workspace opened through a symlink shows every file twice, and one… |
| [`024.99`](024-deferred-review-findings-resolved.md#02499-completion-offers-members-that-cannot-be-called-from-where-it-was-asked) | fixed | 0.3.0 | Completion offers members that cannot be called from where it was as… |
| [`024.100`](024-deferred-review-findings-resolved.md#024100-the-four-features-answer-from-different-code-paths-and-disagree-at-one-position) | fixed | 1.0.0 | The four features answer from different code paths and disagree at o… |
| [`024.101`](024-deferred-review-findings-resolved.md#024101-analysis-runs-per-keystroke-so-the-answers-fall-behind-the-cursor-and-every-wrong-one-is-published) | fixed | 0.2.10 | Analysis runs per keystroke, so the answers fall behind the cursor a… |
| [`024.102`](024-deferred-review-findings-resolved.md#024102-eight-classes-and-the-logic-each-one-could-not-have-happened-under) | fixed | 0.2.16 | Eight classes, and the logic each one could not have happened under |
| [`024.103`](024-deferred-review-findings-resolved.md#024103-a-bare-class-name-inside-a-namespace-answers-with-an-arbitrary-same-named-class) | fixed | 0.2.10 | A bare class name inside a namespace answers with an arbitrary same-… |
| [`024.104`](024-deferred-review-findings-resolved.md#024104-class-methods-do-in-a-concern-is-attributed-to-the-instance-side) | fixed | 0.2.10 | `class_methods do` in a concern is attributed to the instance side |
| [`024.105`](024-deferred-review-findings-resolved.md#024105-visibility-is-not-recorded-for-singleton-methods-at-all) | fixed | 0.2.9 | Visibility is not recorded for singleton methods at all |
| [`024.106`](024-deferred-review-findings-resolved.md#024106-a-module-s-singleton-calls-go-unchecked-module-function-and-extend-self-producing-nothing-is-withdrawn) | fixed | 1.0.0 | A module's singleton calls go unchecked — `module_function` and `ext… |
| [`024.107`](024-deferred-review-findings-resolved.md#024107-an-alias-never-appears-in-completion-though-every-other-feature-knows-it) | fixed | 0.2.9 | An alias never appears in completion, though every other feature kno… |
| [`024.108`](024-deferred-review-findings-resolved.md#024108-protected-methods-are-offered-on-an-explicit-external-receiver) | fixed | 0.2.9 | Protected methods are offered on an explicit external receiver |
| [`024.109`](024-deferred-review-findings-resolved.md#024109-specs-whose-fixture-cannot-distinguish-the-behaviour-they-pin) | fixed | 0.2.12 | Specs whose fixture cannot distinguish the behaviour they pin |
| [`024.110`](024-deferred-review-findings-resolved.md#024110-the-macro-is-reported-and-what-it-might-define-is-not) | fixed | 0.2.13 | The macro is reported, and what it might define is not |
| [`024.111`](024-deferred-review-findings-resolved.md#024111-a-visibility-section-written-inside-a-block-does-not-reach-the-body-it-runs-in) | fixed | 0.2.15 | A visibility section written inside a block does not reach the body … |
| [`024.112`](024-deferred-review-findings-resolved.md#024112-a-bare-constant-is-not-looked-up-through-the-enclosing-class-s-ancestors) | fixed | 0.2.11 | A bare constant is not looked up through the enclosing class's ances… |
| [`024.113`](024-deferred-review-findings-resolved.md#024113-the-publish-funnel-s-memory-is-keyed-by-uri-not-by-buffer) | fixed | 0.2.11 | The publish funnel's memory is keyed by uri, not by buffer |
| [`024.114`](024-deferred-review-findings-resolved.md#024114-module-function-name-cannot-see-a-module-reopened-in-another-file) | fixed | 0.2.11 | `module_function :name` cannot see a module reopened in another file |
| [`024.115`](024-deferred-review-findings-resolved.md#024115-include-m-reaches-m-classmethods-whether-or-not-m-is-a-concern) | fixed | 0.2.11 | `include M` reaches `M::ClassMethods` whether or not M is a Concern |
| [`024.116`](024-deferred-review-findings-resolved.md#024116-def-self-method-missing-and-define-singleton-method-do-not-open-a-surface) | fixed | 0.2.13 | `def self.method_missing` and `define_singleton_method` do not open … |
| [`024.117`](024-deferred-review-findings-resolved.md#024117-the-two-spellings-of-a-class-body-macro-get-opposite-answers) | fixed | 0.2.13 | The two spellings of a class-body macro get opposite answers |
| [`024.118`](024-deferred-review-findings-resolved.md#024118-workspaceindex-stale-compares-versions-across-buffers) | fixed | 0.2.12 | `WorkspaceIndex#stale?` compares versions across buffers |
| [`024.119`](024-deferred-review-findings-resolved.md#024119-twenty-eight-spec-files-assemble-their-own-analysis-stack) | fixed | 0.2.12 | Twenty-eight spec files assemble their own analysis stack |
| [`024.120`](024-deferred-review-findings-resolved.md#024120-the-integration-watcher-example-could-not-retry-and-it-looked-like-a-linux-defect) | fixed | 0.2.12 | The integration watcher example could not retry, and it looked like … |
| [`024.121`](#024121-nothing-measures-how-much-of-this-tree-no-test-would-notice-changing) | open | 1.0.0 | Nothing measures how much of this tree no test would notice changing |
| [`024.122`](024-deferred-review-findings-resolved.md#024122-a-failure-is-turned-into-a-plausible-value-in-72-measured-places) | fixed | 0.2.13 | A failure is turned into a plausible value, in 72 measured places |
| [`024.123`](024-deferred-review-findings-resolved.md#024123-a-private-alias-was-offered-and-the-register-said-it-was-not) | fixed | 0.2.12 | A private alias was offered, and the register said it was not |
| [`024.124`](024-deferred-review-findings-resolved.md#024124-four-entries-named-a-release-that-had-already-shipped-for-the-third-time) | fixed | 0.3.0 | Four entries named a release that had already shipped, for the third… |
| [`024.125`](024-deferred-review-findings-resolved.md#024125-the-packaged-core-is-never-driven-end-to-end-and-two-gates-say-it-is) | fixed | 0.2.17 | The packaged Core is never driven end to end, and two gates say it is |
| [`024.126`](024-deferred-review-findings-resolved.md#024126-a-text-scanner-matches-its-own-prose-exempts-itself-and-stops-checking-a-file-that-can-hold-the-real-thing) | fixed | 0.2.14 | A text scanner matches its own prose, exempts itself, and stops chec… |
| [`024.127`](024-deferred-review-findings-resolved.md#024127-hover-answers-an-empty-string-where-lsp-expects-null) | fixed | 0.2.15 | Hover answers an empty string where LSP expects null |
| [`024.128`](024-deferred-review-findings-resolved.md#024128-integer-arithmetic-answers-a-four-way-union) | fixed | 0.2.15 | Integer arithmetic answers a four-way union |
| [`024.129`](024-deferred-review-findings-resolved.md#024129-no-undefined-method-report-on-a-core-library-receiver) | fixed | 1.0.0 | No undefined-method report on a core-library receiver |
| [`024.130`](024-deferred-review-findings-resolved.md#024130-a-hover-label-drops-the-namespace-when-the-name-was-written-bare-withdrawn-it-does-not-reproduce) | fixed | 0.2.14 | A hover label drops the namespace when the name was written bare — w… |
| [`024.131`](024-deferred-review-findings-resolved.md#024131-after-on-a-nil-local-hover-answers-nil-a-wrong-answer-not-an-absent-one) | fixed | 0.2.15 | After `||=` on a nil local, hover answers `nil` — a wrong answer, no… |
| [`024.132`](024-deferred-review-findings-resolved.md#024132-a-scope-defined-in-a-concern-s-included-do-has-no-type) | fixed | 1.0.0 | A scope defined in a concern's `included do` has no type |
| [`024.133`](024-deferred-review-findings-resolved.md#024133-a-positional-argument-to-a-keyword-only-method-reads-as-nonsense) | fixed | 0.2.15 | A positional argument to a keyword-only method reads as nonsense |
| [`024.134`](024-deferred-review-findings-resolved.md#024134-wait-until-ready-never-returns-for-a-non-rails-workspace) | fixed | 0.2.15 | `wait_until_ready` never returns for a non-Rails workspace |
| [`024.135`](024-deferred-review-findings-resolved.md#024135-observation-runner-deserialises-a-subprocess-s-output-with-marshal-load) | fixed | 0.2.16 | `Observation::Runner` deserialises a subprocess's output with `Marsh… |
| [`024.136`](024-deferred-review-findings-resolved.md#024136-a-route-s-optional-segments-are-detected-by-matching-the-literal-format) | fixed | 0.2.16 | A route's optional segments are detected by matching the literal `(.… |
| [`024.137`](#024137-workspaceindex-search-holds-the-index-lock-for-the-whole-walk) | open | 1.0.0 | `WorkspaceIndex#search` holds the index lock for the whole walk |
| [`024.138`](024-deferred-review-findings-resolved.md#024138-no-test-mixes-a-schema-change-and-a-model-file-change-in-one-batch) | fixed | 0.2.16 | No test mixes a schema change and a model-file change in one batch |
| [`024.139`](024-deferred-review-findings-resolved.md#024139-task-documents-grew-their-own-findings-sections-outside-the-register) | fixed | 0.2.14 | Task documents grew their own findings sections, outside the register |
| [`024.140`](024-deferred-review-findings-resolved.md#024140-a-scripted-edit-doubled-a-register-entry-and-every-check-stayed-green) | fixed | 0.2.14 | A scripted edit doubled a register entry, and every check stayed gre… |
| [`024.141`](024-deferred-review-findings-resolved.md#024141-publishing-md-documented-the-publish-command-that-shipped-a-corrupt-v0-1-2) | fixed | 0.2.14 | `PUBLISHING.md` documented the publish command that shipped a corrup… |
| [`024.142`](024-deferred-review-findings-resolved.md#024142-a-corpus-run-did-not-say-what-it-had-run) | fixed | 0.2.14 | A corpus run did not say what it had run |
| [`024.143`](024-deferred-review-findings-resolved.md#024143-did-i-run-everything-was-answered-from-memory) | fixed | 0.2.14 | "Did I run everything?" was answered from memory |
| [`024.144`](024-deferred-review-findings-resolved.md#024144-a-design-document-restating-a-manifest-is-two-copies-with-nothing-between-them) | fixed | 0.2.14 | A design document restating a manifest is two copies with nothing be… |
| [`024.145`](024-deferred-review-findings-resolved.md#024145-re-deriving-the-example-count-was-three-hand-edits-per-commit) | fixed | 0.2.14 | Re-deriving the example count was three hand edits per commit |
| [`024.146`](024-deferred-review-findings-resolved.md#024146-a-script-crashes-under-a-locale-less-shell-on-the-input-a-check-exists-to-report) | fixed | 0.2.14 | A script crashes under a locale-less shell, on the input a check exi… |
| [`024.147`](024-deferred-review-findings-resolved.md#024147-every-check-was-blind-to-a-file-until-it-was-committed-and-the-commit-gate-runs-before-that) | fixed | 0.2.14 | Every check was blind to a file until it was committed, and the comm… |
| [`024.148`](024-deferred-review-findings-resolved.md#024148-the-check-for-did-the-suite-actually-run-could-not-fail-in-the-case-it-existed-for) | fixed | 0.2.14 | The check for "did the suite actually run" could not fail in the cas… |
| [`024.149`](024-deferred-review-findings-resolved.md#024149-a-review-harness-that-reports-nothing-found-when-its-own-post-processing-crashed) | fixed | 0.2.14 | A review harness that reports "nothing found" when its own post-proc… |
| [`024.150`](024-deferred-review-findings-resolved.md#024150-agents-md-paraphrases-claude-md-and-the-paraphrase-drifts) | fixed | 0.2.18 | `AGENTS.md` paraphrases `CLAUDE.md`, and the paraphrase drifts |
| [`024.151`](#024151-a-check-can-be-disabled-and-no-check-notices-closed-on-one-instalment-in-0-3-2-reopened) | open | 1.0.0 | A check can be disabled, and no check notices — closed on one instal… |
| [`024.152`](024-deferred-review-findings-resolved.md#024152-a-leak-check-counted-every-descriptor-in-the-process-and-flaked-under-load) | fixed | 0.2.14 | A leak check counted every descriptor in the process, and flaked und… |
| [`024.153`](024-deferred-review-findings-resolved.md#024153-a-quarter-of-the-open-work-is-in-no-release-and-0-3-0-has-become-where-the-rest-goes) | fixed | 0.2.15 | A quarter of the open work is in no release, and 0.3.0 has become wh… |
| [`024.154`](024-deferred-review-findings-resolved.md#024154-findings-recorded-in-046-are-truncated-mid-sentence-in-rounds-1-and-3-in-the-same-commit-that-untruncated-round-2) | fixed | 0.2.18 | Findings recorded in 046 are truncated mid-sentence in rounds 1 and … |
| [`024.155`](024-deferred-review-findings-resolved.md#024155-a-register-heading-the-entry-grammar-does-not-match-is-skipped-rather-than-failed-so-an-entry-can-exist-and-be-checked-by-nothing) | fixed | 0.2.16 | A register heading the entry grammar does not match is skipped rathe… |
| [`024.156`](024-deferred-review-findings-resolved.md#024156-the-evidence-extractor-recognises-only-rb-sh-js-and-test-so-typescript-tests-and-ci-job-names-the-sole-evidence-for-eight-gates-are-never-checked) | fixed | 0.2.16 | The evidence extractor recognises only .rb/.sh/.js and test:, so Typ… |
| [`024.157`](024-deferred-review-findings-resolved.md#024157-a-git-subprocess-in-a-throwaway-repository-obeys-the-inherited-git-dir-so-the-suite-commits-to-the-real-repository) | fixed | 0.2.16 | A git subprocess in a throwaway repository obeys the inherited GIT_D… |
| [`024.158`](024-deferred-review-findings-resolved.md#024158-the-executed-pat-mode-example-passes-on-a-release-sh-that-only-warns-because-its-exit-status-comes-from-a-later-check-misreporting-a-non-repository-as-dirty) | fixed | 0.2.16 | The executed PAT-mode example passes on a release.sh that only warns… |
| [`024.159`](024-deferred-review-findings-resolved.md#024159-the-measured-claim-marker-and-the-number-a-reader-sees-are-separate-strings-so-the-prose-can-say-anything-while-the-marker-verifies) | fixed | 0.2.17 | The measured-claim marker and the number a reader sees are separate … |
| [`024.160`](024-deferred-review-findings-resolved.md#024160-counts-in-046-that-describe-this-tree-carry-no-basis-are-not-marked-and-several-are-stale-at-head) | fixed | 0.2.18 | Counts in 046 that describe this tree carry no basis, are not marked… |
| [`024.161`](024-deferred-review-findings-resolved.md#024161-046-s-round-3-correction-states-that-the-4-000-lines-of-revert-phrase-is-removed-the-phrase-is-still-the-file-s-closing-sentence) | fixed | 0.2.17 | 046's round-3 correction states that the "4,000 lines of revert" phr… |
| [`024.162`](024-deferred-review-findings-resolved.md#024162-046-s-recorded-departure-from-the-drive-round-rests-on-a-false-enumeration-of-the-change-set) | fixed | 0.2.16 | 046's recorded departure from the `drive` round rests on a false enu… |
| [`024.163`](024-deferred-review-findings-resolved.md#024163-046-s-round-2-header-asserts-every-attacker-worked-in-a-clean-tree-and-046-s-own-recorded-findings-say-the-tree-was-dirty-and-changing-throughout) | fixed | 0.2.15 | 046's round-2 header asserts every attacker worked in a clean tree, … |
| [`024.164`](024-deferred-review-findings-resolved.md#024164-046-states-finding-totals-whose-stated-dispositions-do-not-account-for-them) | fixed | 0.2.18 | 046 states finding totals whose stated dispositions do not account f… |
| [`024.165`](024-deferred-review-findings-resolved.md#024165-046-keeps-138-acceptance-boxes-on-the-stated-ground-that-no-box-has-ever-been-ticked-56-are-ticked-13-of-them-in-a-file-this-change-set-edited) | fixed | 0.2.17 | 046 keeps 138 acceptance boxes on the stated ground that no box has … |
| [`024.166`](024-deferred-review-findings-resolved.md#024166-two-rows-of-046-s-checks-table-describe-checks-that-were-built-differently-and-the-changed-shape-list-omits-one) | fixed | 0.2.16 | Two rows of 046's checks table describe checks that were built diffe… |
| [`024.167`](024-deferred-review-findings-resolved.md#024167-046-s-three-review-rounds-record-no-per-place-tracking-so-claude-md-s-same-place-rule-cannot-be-applied-and-was-not) | fixed | 0.2.18 | 046's three review rounds record no per-place tracking, so CLAUDE.md… |
| [`024.168`](024-deferred-review-findings-resolved.md#024168-the-ledger-s-reason-for-keeping-05-protocol-md-s-section-numbering-counts-four-source-comments-where-one-exists-and-the-claim-was-copied-into-the-shipped-document) | fixed | 0.2.16 | The ledger's reason for keeping 05-protocol.md's section numbering c… |
| [`024.169`](024-deferred-review-findings-resolved.md#024169-check-doc-links-rb-s-citation-comment-describes-anchor-punctuation-stripping-that-no-caller-performs) | fixed | 0.2.16 | `check_doc_links.rb`'s CITATION comment describes anchor/punctuation… |
| [`024.170`](024-deferred-review-findings-resolved.md#024170-the-doubled-entry-check-counts-area-lines-so-a-body-duplicated-anywhere-below-that-line-is-invisible) | fixed | 0.2.16 | The doubled-entry check counts `**Area:**` lines, so a body duplicat… |
| [`024.171`](024-deferred-review-findings-resolved.md#024171-three-entries-closed-in-0-2-14-state-as-done-something-head-contradicts-two-of-them-naming-a-countermeasure-that-was-never-built) | fixed | 0.2.18 | Three entries closed in 0.2.14 state as done something HEAD contradi… |
| [`024.172`](024-deferred-review-findings-resolved.md#024172-four-counts-derived-about-this-tree-are-wrong-and-unmarked-one-of-them-inside-the-entry-about-a-record-that-drifted) | fixed | 0.2.18 | Four counts derived about this tree are wrong and unmarked, one of t… |
| [`024.173`](024-deferred-review-findings-resolved.md#024173-the-shipped-target-guard-sees-only-kind-defect-and-released-in-is-written-by-16-entries-and-read-by-no-check) | fixed | 0.2.17 | The shipped-target guard sees only `kind: defect`, and `released-in:… |
| [`024.174`](024-deferred-review-findings-resolved.md#024174-a-relative-markdown-link-beginning-docs-is-resolved-against-the-repository-root-instead-of-the-citing-file-s-directory) | fixed | 0.2.16 | A relative Markdown link beginning `docs/` is resolved against the r… |
| [`024.175`](024-deferred-review-findings-resolved.md#024175-doc-link-resolution-goes-through-file-file-so-a-case-only-typo-passes-on-macos-and-fails-on-linux-and-github) | fixed | 0.2.16 | Doc-link resolution goes through File.file?, so a case-only typo pas… |
| [`024.176`](024-deferred-review-findings-resolved.md#024176-the-deletion-marker-marker-admits-a-pointer-to-a-renamed-file-which-the-paragraph-defining-it-says-is-still-a-failure) | fixed | 0.2.16 | The `[deletion marker]` marker admits a pointer to a renamed file, w… |
| [`024.177`](024-deferred-review-findings-resolved.md#024177-check-doc-links-names-only-an-enumerated-set-of-docs-subdirectories-so-a-citation-in-any-other-one-is-silently-unchecked) | fixed | 0.2.16 | check_doc_links names only an enumerated set of docs subdirectories,… |
| [`024.178`](024-deferred-review-findings-resolved.md#024178-check-doc-links-founding-census-is-stated-as-living-entirely-in-source-comments-one-of-the-nineteen-was-in-a-markdown-document) | fixed | 0.2.16 | check_doc_links' founding census is stated as living entirely in sou… |
| [`024.179`](024-deferred-review-findings-resolved.md#024179-hand-typed-counts-in-check-doc-links-header-do-not-reproduce-and-none-carries-a-measured-marker) | fixed | 0.2.16 | Hand-typed counts in check_doc_links' header do not reproduce, and n… |
| [`024.180`](024-deferred-review-findings-resolved.md#024180-the-citation-guard-reads-nine-file-extensions-so-the-published-site-s-register-pointers-are-outside-every-check) | fixed | 0.2.16 | The citation guard reads nine file extensions, so the published site… |
| [`024.181`](024-deferred-review-findings-resolved.md#024181-the-measured-claim-scanner-reads-four-hand-written-globs-so-a-marker-anywhere-else-is-inert) | fixed | 0.2.17 | The measured-claim scanner reads four hand-written globs, so a marke… |
| [`024.182`](024-deferred-review-findings-resolved.md#024182-a-sub-numbered-register-entry-is-invisible-to-the-citation-guard-and-a-citation-of-one-truncates-to-its-parent) | fixed | 0.2.16 | A sub-numbered register entry is invisible to the citation guard, an… |
| [`024.183`](024-deferred-review-findings-resolved.md#024183-the-citation-guard-skips-the-register-itself-where-most-024-n-cross-references-are-written) | fixed | 0.2.16 | The citation guard skips the register itself, where most `024.N` cro… |
| [`024.184`](024-deferred-review-findings-resolved.md#024184-a-dated-rev-claim-is-silently-derived-from-the-present-tree-unless-the-deriver-happens-to-use-the-revision) | fixed | 0.2.17 | A dated `@<rev>` claim is silently derived from the present tree unl… |
| [`024.185`](024-deferred-review-findings-resolved.md#024185-a-second-measured-marker-on-the-same-line-is-never-parsed) | fixed | 0.2.17 | A second `<!-- measured: -->` marker on the same line is never parsed |
| [`024.186`](024-deferred-review-findings-resolved.md#024186-mutex-sites-counts-the-string-mutex-new-so-a-comment-mentioning-it-inflates-the-documented-lock-count) | fixed | 0.2.17 | `mutex-sites` counts the string `Mutex.new`, so a comment mentioning… |
| [`024.187`](024-deferred-review-findings-resolved.md#024187-a-single-nul-or-invalid-byte-clears-a-whole-file-from-the-home-path-scan-and-no-example-can-fail-on-it) | fixed | 0.2.17 | A single NUL or invalid byte clears a whole file from the home-path … |
| [`024.188`](024-deferred-review-findings-resolved.md#024188-the-home-path-scanner-dereferences-a-symlink-instead-of-reading-the-blob-git-commits) | fixed | 0.2.17 | The home-path scanner dereferences a symlink instead of reading the … |
| [`024.189`](024-deferred-review-findings-resolved.md#024189-the-home-path-pattern-matches-one-spelling-so-every-other-spelling-of-the-same-real-path-passes) | fixed | 0.2.17 | The home-path pattern matches one spelling, so every other spelling … |
| [`024.190`](024-deferred-review-findings-resolved.md#024190-annotated-tag-messages-are-a-pushed-public-channel-neither-mode-of-the-home-path-check-scans) | fixed | 0.2.17 | Annotated tag messages are a pushed public channel neither mode of t… |
| [`024.191`](024-deferred-review-findings-resolved.md#024191-as-utf8-s-comment-describes-a-hazard-the-same-file-s-utf8-require-already-removed) | fixed | 0.2.16 | as_utf8's comment describes a hazard the same file's utf8 require al… |
| [`024.192`](024-deferred-review-findings-resolved.md#024192-the-case-sensitivity-decision-is-justified-by-a-count-of-37-that-was-never-right) | fixed | 0.2.16 | The case-sensitivity decision is justified by a count of 37 that was… |
| [`024.193`](024-deferred-review-findings-resolved.md#024193-existence-is-a-suffix-glob-and-any-test-name-passes-unconditionally-so-a-citation-naming-a-file-that-does-not-exist-is-accepted) | fixed | 0.2.16 | Existence is a suffix glob and any test: name passes unconditionally… |
| [`024.194`](024-deferred-review-findings-resolved.md#024194-release-gate-spec-s-wiring-corpus-includes-untracked-files-so-uncommitted-local-text-satisfies-a-gate-s-something-invokes-this) | fixed | 0.2.16 | release_gate_spec's wiring corpus includes untracked files, so uncom… |
| [`024.195`](024-deferred-review-findings-resolved.md#024195-every-prose-statement-of-what-the-preflight-gate-runs-is-stale-and-nothing-derives-any-of-them) | fixed | 0.2.16 | Every prose statement of what the preflight gate runs is stale, and … |
| [`024.196`](024-deferred-review-findings-resolved.md#024196-the-measurement-that-justifies-reading-per-example-status-is-quoted-three-times-attributed-to-a-different-file-each-time-and-matches-none-of-them) | fixed | 0.2.17 | The measurement that justifies reading per-example status is quoted … |
| [`024.197`](024-deferred-review-findings-resolved.md#024197-0-2-14-s-review-loop-edited-its-own-standard-and-added-a-capability-between-rounds-with-no-departure-recorded) | fixed | 0.2.18 | 0.2.14's review loop edited its own standard and added a capability … |
| [`024.198`](024-deferred-review-findings-resolved.md#024198-the-packaged-artifact-inspection-count-is-derived-from-the-directory-alone-so-a-grep-aimed-at-the-wrong-pattern-or-with-wider-exclusions-still-reports-a-healthy-count) | fixed | 0.2.16 | The packaged-artifact inspection count is derived from the directory… |
| [`024.199`](024-deferred-review-findings-resolved.md#024199-the-guard-spec-s-absolute-grep-pin-is-satisfied-by-the-advisory-grep-and-its-bare-grep-scan-cannot-see-an-indented-call) | fixed | 0.2.16 | The guard spec's absolute-grep pin is satisfied by the advisory grep… |
| [`024.200`](024-deferred-review-findings-resolved.md#024200-nothing-checks-that-release-sh-parses-so-a-syntax-error-past-the-first-refusal-leaves-every-check-green) | fixed | 0.2.16 | Nothing checks that release.sh parses, so a syntax error past the fi… |
| [`024.201`](024-deferred-review-findings-resolved.md#024201-the-not-yet-escape-hatch-is-guarded-against-a-hand-copied-two-suite-list-that-has-drifted-from-the-three-suite-table-it-covers) | fixed | 0.2.16 | The NOT YET escape hatch is guarded against a hand-copied two-suite … |
| [`024.202`](024-deferred-review-findings-resolved.md#024202-the-release-tag-accounting-invariant-runs-nowhere-continuous-the-job-that-runs-the-suite-checks-out-without-tags) | fixed | 0.2.16 | The release-tag accounting invariant runs nowhere continuous: the jo… |
| [`024.203`](024-deferred-review-findings-resolved.md#024203-suites-ran-spec-s-ci-yml-link-asserts-a-text-substring-so-it-passes-for-a-step-that-has-been-deleted-commented-out-or-disabled) | fixed | 0.2.16 | suites_ran_spec's ci.yml link asserts a text substring, so it passes… |
| [`024.204`](024-deferred-review-findings-resolved.md#024204-the-git-ls-files-guard-reads-49-files-in-two-directories-so-the-enumeration-it-forbids-is-invisible-everywhere-else-in-the-tree) | fixed | 0.2.16 | The `git ls-files` guard reads 49 files in two directories, so the e… |
| [`024.205`](024-deferred-review-findings-resolved.md#024205-the-duplicate-heading-check-tracks-a-fence-by-its-character-and-not-its-length-so-a-four-backtick-block-leaves-the-rest-of-the-file-unread) | fixed | 0.2.16 | The duplicate-heading check tracks a fence by its character and not … |
| [`024.206`](024-deferred-review-findings-resolved.md#024206-the-duplicate-heading-check-sees-only-unindented-h1-and-h2-while-024-140-records-the-guarantee-as-every-heading) | fixed | 0.2.16 | The duplicate-heading check sees only unindented h1 and h2, while `0… |
| [`024.207`](024-deferred-review-findings-resolved.md#024207-two-decisions-in-the-duplicate-heading-fence-parser-have-no-fixture-that-can-distinguish-them) | fixed | 0.2.16 | Two decisions in the duplicate-heading fence parser have no fixture … |
| [`024.208`](024-deferred-review-findings-resolved.md#024208-encoding-default-internal-nil-is-the-half-of-the-locale-fix-that-nothing-pins) | fixed | 0.2.16 | `Encoding.default_internal = nil` is the half of the locale fix that… |
| [`024.209`](024-deferred-review-findings-resolved.md#024209-the-5-status-bar-comparison-is-set-equality-against-a-regex-sample-of-clientpresentation-ts-not-against-the-file-s-status-strings-and-two-records-state-the-stronger-guarantee) | fixed | 0.2.16 | The §5 status-bar comparison is set equality against a regex sample … |
| [`024.210`](024-deferred-review-findings-resolved.md#024210-the-plugin-sdk-check-asks-whether-a-name-is-defined-anywhere-under-core-lib-ovallsp-plugins-not-whether-it-is-callable-on-the-receiver-the-document-shows) | fixed | 0.2.16 | The plugin-sdk check asks whether a name is defined anywhere under c… |
| [`024.211`](024-deferred-review-findings-resolved.md#024211-check-pinned-mutations-rb-verify-only-prints-the-applier-s-conclusion-after-applying-nothing) | fixed | 0.2.16 | `check_pinned_mutations.rb --verify-only` prints the applier's concl… |
| [`024.212`](024-deferred-review-findings-resolved.md#024212-pinned-mutations-yml-s-header-documents-the-mechanism-the-applier-abandoned-and-a-scope-it-no-longer-has) | fixed | 0.2.16 | pinned_mutations.yml's header documents the mechanism the applier ab… |
| [`024.213`](024-deferred-review-findings-resolved.md#024213-a-mutation-entry-s-stated-reason-describes-a-mutation-different-from-the-one-it-encodes) | fixed | 0.2.16 | A mutation entry's stated reason describes a mutation different from… |
| [`024.214`](024-deferred-review-findings-resolved.md#024214-generate-sbom-rb-s-header-tells-the-reader-a-stale-sbom-is-caught-by-nobody-in-the-release-that-made-a-spec-catch-it) | fixed | 0.2.16 | generate_sbom.rb's header tells the reader a stale SBOM is caught by… |
| [`024.215`](024-deferred-review-findings-resolved.md#024215-a-scripted-comment-rewrite-in-corpus-diagnostics-rb-cut-a-sentence-mid-clause-and-nothing-in-the-tree-can-see-it) | fixed | 0.2.16 | A scripted comment rewrite in corpus_diagnostics.rb cut a sentence m… |
| [`024.216`](024-deferred-review-findings-resolved.md#024216-the-register-s-entry-number-is-parsed-by-six-readers-with-three-grammars-so-a-sub-numbered-entry-is-indexed-as-a-duplicate-of-its-parent) | fixed | 0.2.16 | The register's entry number is parsed by six readers with three gram… |
| [`024.217`](024-deferred-review-findings-resolved.md#024217-rescue-verdicts-yml-s-header-tells-a-reader-the-98-arguments-are-unargued-defaults-and-names-a-verdict-the-checker-rejects-as-the-safe-one) | fixed | 0.2.16 | `rescue_verdicts.yml`'s header tells a reader the 98 arguments are u… |
| [`024.218`](024-deferred-review-findings-resolved.md#024218-six-isolated-agents-branched-from-the-wrong-commit-and-the-evidence-was-deleted-before-it-was-checked) | fixed | 0.2.15 | Six isolated agents branched from the wrong commit, and the evidence… |
| [`024.219`](024-deferred-review-findings-resolved.md#024219-a-three-part-claim-shipped-with-one-part-pinned-and-the-other-two-were-false) | fixed | 0.2.15 | A three-part claim shipped with one part pinned, and the other two w… |
| [`024.220`](024-deferred-review-findings-resolved.md#024220-the-interpreter-sessions-pasted-through-this-tree-are-never-re-run) | fixed | 0.2.16 | The interpreter sessions pasted through this tree are never re-run |
| [`024.221`](024-deferred-review-findings-resolved.md#024221-a-block-whose-receiver-cannot-be-vouched-for-contains-a-private-that-ruby-would-let-through) | fixed | 1.0.0 | A block whose receiver cannot be vouched for contains a `private` th… |
| [`024.223`](024-deferred-review-findings-resolved.md#024223-one-unresolvable-include-in-a-project-s-own-rbs-turns-its-whole-class-into-false-reports) | fixed | 0.2.15 | One unresolvable `include` in a project's own RBS turns its whole cl… |
| [`024.224`](024-deferred-review-findings-resolved.md#024224-a-type-declared-only-in-sig-is-reported-incompatible-with-itself-the-half-0-3-2-did-not-fix) | fixed | 1.0.0 | A type declared only in `sig/` is reported incompatible with itself … |
| [`024.225`](024-deferred-review-findings-resolved.md#024225-a-scripted-edit-inserted-the-entire-file-before-its-own-anchor-and-the-line-count-was-the-only-symptom) | fixed | 0.2.16 | A scripted edit inserted the entire file before its own anchor, and … |
| [`024.226`](024-deferred-review-findings-resolved.md#024226-an-argument-written-as-a-paren-less-call-is-judged-by-its-own-last-argument) | fixed | 0.2.15 | An argument written as a paren-less call is judged by its own last a… |
| [`024.227`](024-deferred-review-findings-resolved.md#024227-every-outline-symbol-s-selectionrange-was-its-whole-declaration) | fixed | 0.2.15 | Every outline symbol's `selectionRange` was its whole declaration |
| [`024.228`](024-deferred-review-findings-resolved.md#024228-every-stdlib-klass-method-answered-nothing-in-three-features-at-once) | fixed | 0.2.15 | Every stdlib `Klass.method(` answered nothing, in three features at … |
| [`024.229`](024-deferred-review-findings-resolved.md#024229-signature-help-says-nothing-at-the-top-level-of-a-file-and-cannot-be-fixed-the-way-the-register-says) | fixed | 0.3.0 | Signature help says nothing at the top level of a file, and cannot b… |
| [`024.230`](024-deferred-review-findings-resolved.md#024230-a-top-level-def-is-indexed-with-no-owner-so-nothing-can-look-it-up) | fixed | 0.2.18 | A top-level `def` is indexed with no owner, so nothing can look it up |
| [`024.231`](024-deferred-review-findings-resolved.md#024231-a-permission-written-down-once-was-still-missed-and-the-script-that-hid-it-said-the-opposite) | fixed | 0.2.15 | A permission written down once was still missed, and the script that… |
| [`024.232`](024-deferred-review-findings-resolved.md#024232-the-fixture-proving-a-check-has-teeth-lost-its-own-teeth-when-a-version-shipped) | fixed | 0.2.15 | The fixture proving a check has teeth lost its own teeth when a vers… |
| [`024.233`](024-deferred-review-findings-resolved.md#024233-the-guard-against-naming-a-shipped-release-could-not-fire-until-the-release-had-shipped) | fixed | 0.2.16 | The guard against naming a shipped release could not fire until the … |
| [`024.234`](024-deferred-review-findings-resolved.md#024234-the-plugin-subsystem-was-unreachable-from-the-shipped-product-and-eight-documents-said-otherwise) | fixed | 0.2.16 | The plugin subsystem was unreachable from the shipped product, and e… |
| [`024.237`](024-deferred-review-findings-resolved.md#024237-four-shapes-stopped-reporting-by-declining-on-the-body-not-by-reading-it) | fixed | 1.0.0 | Four shapes stopped reporting by declining on the body, not by readi… |
| [`024.238`](024-deferred-review-findings-resolved.md#024238-alias-to-a-method-an-included-module-declares-is-reported-as-unknown) | fixed | 0.3.0 | `alias` to a method an included module declares is reported as unkno… |
| [`024.239`](024-deferred-review-findings-resolved.md#024239-a-name-ruby-gives-every-object-reported-missing-because-rbs-omits-it) | fixed | 0.2.16 | A name Ruby gives every object, reported missing because RBS omits it |
| [`024.240`](024-deferred-review-findings-resolved.md#024240-hover-answers-nothing-in-a-view-where-completion-and-go-to-definition-both-answer) | fixed | 0.2.16 | Hover answers nothing in a view where completion and go-to-definitio… |
| [`024.241`](024-deferred-review-findings-resolved.md#024241-find-references-answers-from-a-comment-a-bare-literal-and-end) | fixed | 0.2.16 | Find References answers from a comment, a bare literal, and `end` |
| [`024.242`](024-deferred-review-findings-resolved.md#024242-a-class-held-in-a-local-variable-loses-an-rbs-overload) | fixed | 0.2.16 | A class held in a local variable loses an RBS overload |
| [`024.243`](024-deferred-review-findings-resolved.md#024243-signature-help-says-nothing-for-a-receiverless-call-inside-a-module-body) | fixed | 1.0.0 | Signature help says nothing for a receiverless call inside a module … |
| [`024.244`](024-deferred-review-findings-resolved.md#024244-preparerename-is-refused-on-any-class-or-module-written-inside-a-module-class-body-while-th) | fixed | 0.2.17 | prepareRename is refused on any class or module written inside a `mo… |
| [`024.245`](024-deferred-review-findings-resolved.md#024245-server-prepare-rename-result-does-not-call-ensure-reference-index-current-while-referenc) | fixed | 0.3.0 | `Server#prepare_rename_result` does not call `#ensure_reference_inde… |
| [`024.246`](024-deferred-review-findings-resolved.md#024246-one-unresolvable-include-in-a-project-s-own-rbs-makes-the-engine-report-a-method-the-same-file) | fixed | 0.2.17 | One unresolvable `include` in a project's own RBS makes the engine r… |
| [`024.247`](024-deferred-review-findings-resolved.md#024247-a-constant-declared-only-in-a-signature-file-is-reported-cannot-resolve-constant-when-that-fil) | fixed | 0.2.17 | A constant declared only in a signature file is reported `cannot res… |
| [`024.248`](024-deferred-review-findings-resolved.md#024248-diagnostics-engine-ancestor-names-calls-ancestorentry-name-with-no-identified-guard-so) | fixed | 0.2.17 | `Diagnostics::Engine#ancestor_names` calls `AncestorEntry#name` with… |
| [`024.249`](024-deferred-review-findings-resolved.md#024249-queryservice-member-available-on-asked-the-signature-environment-about-the-union-branch-s-own) | fixed | 0.2.17 | `QueryService#member_available_on?` asked the signature environment … |
| [`024.250`](024-deferred-review-findings-resolved.md#024250-queryservice-member-available-on-cannot-answer-about-a-nil-branch-so-every-member-of-a-nil) | fixed | 0.2.17 | `QueryService#member_available_on?` cannot answer about a `nil` bran… |
| [`024.251`](024-deferred-review-findings-resolved.md#024251-def-local-method-is-recorded-on-the-lexically-enclosing-class) | fixed | 0.2.17 | `def <local>.method` is recorded on the lexically enclosing class |
| [`024.252`](024-deferred-review-findings-resolved.md#024252-conditional-says-a-method-is-on-every-branch-of-a-union-when-one-branch-declares-it-private-s) | fixed | 0.2.17 | `conditional` says a method is on every branch of a Union when one b… |
| [`024.253`](024-deferred-review-findings-resolved.md#024253-every-object-kernel-inherited-name-on-a-union-of-two-workspace-classes-was-labelled-one-branch-o) | fixed | 0.2.17 | Every Object/Kernel-inherited name on a Union of two workspace class… |
| [`024.254`](024-deferred-review-findings-resolved.md#024254-active-record-s-own-api-is-labelled-one-branch-only-on-a-union-of-two-models-so-save-destroy) | fixed | 0.2.17 | Active Record's own API is labelled one-branch-only on a Union of tw… |
| [`024.255`](024-deferred-review-findings-resolved.md#024255-completion-answered-nothing-at-all-for-a-union-of-class-objects-k-cond-foo-bar-then-k) | fixed | 0.2.17 | Completion answered nothing at all for a Union of class objects — `k… |
| [`024.256`](024-deferred-review-findings-resolved.md#024256-go-to-definition-still-answers-nothing-for-a-union-of-class-objects-and-this-patch-makes-the-as) | fixed | 0.2.17 | Go to definition still answers nothing for a Union of class objects,… |
| [`024.257`](024-deferred-review-findings-resolved.md#024257-an-unrooted-compact-class-path-whose-head-resolves-outward-gets-the-enclosing-frame-glued-onto-i) | fixed | 0.2.17 | An unrooted compact class path whose head resolves OUTWARD gets the … |
| [`024.258`](024-deferred-review-findings-resolved.md#024258-visit-def-node-s-method-level-ensure-popped-scope-stack-for-a-push-its-early-return-ha) | fixed | 0.2.17 | `#visit_def_node`'s method-level `ensure` popped `@scope_stack` for … |
| [`024.259`](024-deferred-review-findings-resolved.md#024259-the-same-ensure-restored-included-hook-parameter-from-a-local-the-early-return-never-assi) | fixed | 0.2.17 | The same `ensure` restored `@included_hook_parameter` from a local t… |
| [`024.260`](024-deferred-review-findings-resolved.md#024260-textdocument-rename-on-a-local-misses-every-binding-written-as-a-compound-or-target-node) | fixed | 0.2.17 | `textDocument/rename` on a local misses every binding written as a c… |
| [`024.261`](024-deferred-review-findings-resolved.md#024261-visit-lambda-node-pushes-no-scope-frame-where-visit-block-node-does-so-a-lambda-body-shar) | fixed | 0.2.17 | `#visit_lambda_node` pushes no scope frame where `#visit_block_node`… |
| [`024.262`](024-deferred-review-findings-resolved.md#024262-rename-leaves-a-closed-over-local-s-uses-inside-a-block-behind-producing-code-that-no-longer-ru) | fixed | 0.2.17 | Rename leaves a closed-over local's uses inside a block behind, prod… |
| [`024.263`](024-deferred-review-findings-resolved.md#024263-rename-rewrites-an-arrow-lambda-s-own-parameter-when-renaming-a-same-named-enclosing-local-sile) | fixed | 0.2.17 | Rename rewrites an arrow lambda's own parameter when renaming a same… |
| [`024.264`](024-deferred-review-findings-resolved.md#024264-a-false-unknown-method-on-a-concern-s-class-methods) | fixed | 0.2.17 | a false `unknown-method` on a concern's class methods |
| [`024.265`](024-deferred-review-findings-resolved.md#024265-the-same-ensure-popped-the-scope-stack-without-a-matching-push-so-one-def-inside-a-nameless) | fixed | 0.2.17 | the same `ensure` popped the scope stack without a matching push, so… |
| [`024.266`](024-deferred-review-findings-resolved.md#024266-find-references-and-rename-ignore-four-of-prism-s-six-local-variable-node-kinds) | done | 0.2.17 | Find References and Rename ignore four of Prism's six local-variable… |
| [`024.267`](024-deferred-review-findings-resolved.md#024267-latent-spec-suite-only) | done | 0.2.17 | latent, spec suite only |
| [`024.268`](024-deferred-review-findings-resolved.md#024268-agentprocessmanager-force-kill-the-sigkill-escalation-behind-a-sigterm-that-never-landed-i) | fixed | 0.2.17 | `AgentProcessManager#force_kill` — the SIGKILL escalation behind a S… |
| [`024.269`](024-deferred-review-findings-resolved.md#024269-agentprocessmanager-alive-is-asserted-only-in-the-false-direction) | fixed | 0.2.17 | `AgentProcessManager#alive?` is asserted only in the false direction |
| [`024.270`](024-deferred-review-findings-resolved.md#024270-not-a-defect-recorded-so-nobody-promotes-it-into-one) | done | 0.2.17 | Not a defect — recorded so nobody promotes it into one |
| [`024.271`](024-deferred-review-findings-resolved.md#024271-renaming-a-local-leaves-def-local-method-behind-so-the-file-stops-running) | fixed | 0.2.17 | Renaming a local leaves `def <local>.method` behind, so the file sto… |
| [`024.272`](024-deferred-review-findings-resolved.md#024272-renaming-a-local-leaves-every-value-omitted-shorthand-behind-so-the-rename-is-still-partial) | fixed | 0.2.17 | Renaming a local leaves every value-omitted shorthand behind, so the… |
| [`024.273`](024-deferred-review-findings-resolved.md#024273-renaming-a-local-that-is-a-parameter-leaves-the-parameter-behind-and-the-answer-can-be-silent) | fixed | 0.3.0 | Renaming a local that is a parameter leaves the parameter behind, an… |
| [`024.274`](024-deferred-review-findings-resolved.md#024274-an-underscore-prefixed-target-is-not-recorded-because-ruby-lets-one-pattern-bind-it-twice) | fixed | 0.3.0 | An underscore-prefixed target is not recorded, because Ruby lets one… |
| [`024.275`](024-deferred-review-findings-resolved.md#024275-a-workspace-identity-example-fails-only-in-a-full-suite-run-and-not-reproducibly) | fixed | 0.3.2 | A workspace-identity example fails only in a full-suite run, and not… |
| [`024.276`](024-deferred-review-findings-resolved.md#024276-a-closing-pass-retargeted-54-entries-at-0-3-0-and-53-of-them-give-one-of-two-pasted-reasons) | fixed | 0.2.17 | A closing pass retargeted 54 entries at 0.3.0, and 53 of them give o… |
| [`024.277`](024-deferred-review-findings-resolved.md#024277-a-local-variable-s-identity-follows-the-cref-so-a-block-that-changes-self-splits-it) | fixed | 0.2.17 | A local variable's identity follows the cref, so a block that change… |
| [`024.278`](024-deferred-review-findings-resolved.md#024278-a-local-variable-s-identity-has-no-file-in-it-so-renaming-one-edits-another-file) | fixed | 0.2.17 | A local variable's identity has no file in it, so renaming one edits… |
| [`024.279`](024-deferred-review-findings-resolved.md#024279-the-rename-oracle-put-the-caret-in-the-wrong-place-so-its-first-numbers-were-part-measurement) | fixed | 0.2.17 | The rename oracle put the caret in the wrong place, so its first num… |
| [`024.280`](024-deferred-review-findings-resolved.md#024280-renaming-a-local-bound-by-a-regexp-named-capture-leaves-the-capture-silently) | fixed | 0.2.18 | Renaming a local bound by a regexp named capture leaves the capture,… |
| [`024.281`](024-deferred-review-findings-resolved.md#024281-the-erb-integration-test-asserted-an-answer-the-engine-correctly-declines) | fixed | 0.2.17 | The `.erb` integration test asserted an answer the engine correctly … |
| [`024.282`](024-deferred-review-findings-resolved.md#024282-ci-was-red-on-main-for-a-week-and-nothing-in-the-tree-said-so) | fixed | 0.2.17 | CI was red on `main` for a week and nothing in the tree said so |
| [`024.283`](024-deferred-review-findings-resolved.md#024283-the-packaged-core-is-driven-only-on-linux-so-the-macos-build-is-still-smoke-tested) | fixed | 0.3.2 | The packaged Core is driven only on Linux, so the macOS build is sti… |
| [`024.284`](024-deferred-review-findings-resolved.md#024284-nothing-local-can-see-that-ci-is-red-and-preflight-does-not-run-the-extension) | fixed | 0.2.18 | Nothing local can see that CI is red, and preflight does not run the… |
| [`024.285`](024-deferred-review-findings-resolved.md#024285-three-interpreter-sessions-resolved-against-whatever-the-machine-had-installed) | fixed | 0.2.17 | Three interpreter sessions resolved against whatever the machine had… |
| [`024.286`](024-deferred-review-findings-resolved.md#024286-a-session-recorded-on-one-ruby-was-compared-against-another-so-the-3-3-job-called-true-answers-wrong) | fixed | 0.2.17 | A session recorded on one Ruby was compared against another, so the … |
| [`024.287`](024-deferred-review-findings-resolved.md#024287-the-informational-ruby-4-0-job-reported-five-checkout-failures-and-one-real-difference) | fixed | 0.2.18 | The informational Ruby 4.0 job reported five checkout failures and o… |
| [`024.288`](024-deferred-review-findings-resolved.md#024288-ruby-4-0-puts-a-fourth-name-on-object-that-rbs-does-not-declare) | fixed | 0.3.2 | Ruby 4.0 puts a fourth name on Object that RBS does not declare |
| [`024.289`](024-deferred-review-findings-resolved.md#024289-a-class-that-includes-an-unread-module-is-not-checked-at-class-level-so-a-typo-there-is-silent) | fixed | 1.0.0 | A class that includes an unread module is not checked at class level… |
| [`024.290`](#024290-nothing-is-reported-about-a-call-whose-receiver-is-object) | open | 1.0.0 | Nothing is reported about a call whose receiver is `Object` |
| [`024.291`](024-deferred-review-findings-resolved.md#024291-a-repeated-key-in-a-metadata-block-is-resolved-silently-and-one-of-them-discarded-a-withdrawal) | fixed | 0.2.18 | A repeated key in a metadata block is resolved silently, and one of … |
| [`024.292`](024-deferred-review-findings-resolved.md#024292-045-disagrees-with-its-own-table-about-what-0-3-0-is-blocked-on) | fixed | 0.3.0 | `045` disagrees with its own table about what 0.3.0 is blocked on |
| [`024.293`](024-deferred-review-findings-resolved.md#024293-check-pinned-mutations-rb-reads-a-skipped-example-as-a-mutation-that-escaped) | fixed | 0.3.0 | `check_pinned_mutations.rb` reads a skipped example as a mutation th… |
| [`024.294`](024-deferred-review-findings-resolved.md#024294-a-template-s-ivar-receiver-is-not-checked-and-its-type-is-one-action-s) | fixed | 1.0.0 | A template's `@ivar` receiver is not checked, and its type is one ac… |
| [`024.295`](024-deferred-review-findings-resolved.md#024295-the-gem-index-is-fetched-on-every-boot-and-persisted-nowhere) | fixed | 1.0.0 | The gem index is fetched on every boot and persisted nowhere |
| [`024.296`](024-deferred-review-findings-resolved.md#024296-renaming-a-local-a-pattern-also-binds-rewrites-the-rest-and-leaves-the-pattern) | fixed | 0.3.2 | Renaming a local a pattern also binds rewrites the rest and leaves t… |
| [`024.297`](024-deferred-review-findings-resolved.md#024297-call-hierarchy-lists-no-callee-reached-through-send-super-or-a-macro) | fixed | 1.0.0 | Call hierarchy lists no callee reached through `send`, `super` or a … |
| [`024.298`](024-deferred-review-findings-resolved.md#024298-an-inlay-hint-on-foo-new-names-new-s-parameters-not-initialize-s) | fixed | 1.0.0 | An inlay hint on `Foo.new(...)` names `new`'s parameters, not `initi… |
| [`024.299`](024-deferred-review-findings-resolved.md#024299-completion-on-a-relation-offers-none-of-the-model-s-own-scopes-or-class-methods) | fixed | 1.0.0 | Completion on a relation offers none of the model's own scopes or cl… |
| [`024.300`](024-deferred-review-findings-resolved.md#024300-ivar-completion-offers-nothing-from-a-superclass-or-an-included-concern) | fixed | 1.0.0 | `@ivar` completion offers nothing from a superclass or an included c… |
| [`024.301`](024-deferred-review-findings-resolved.md#024301-the-route-helper-quick-fix-ignores-the-path-url-split-and-the-helper-s-arity) | fixed | 1.0.0 | The route-helper quick fix ignores the `_path`/`_url` split and the … |
| [`024.302`](024-deferred-review-findings-resolved.md#024302-the-def-quick-fix-is-offered-for-one-receiver-shape-of-three) | fixed | 1.0.0 | The `def` quick fix is offered for one receiver shape of three |
| [`024.303`](024-deferred-review-findings-resolved.md#024303-a-multiple-assignment-s-targets-get-no-inlay-hint) | fixed | 1.0.0 | A multiple assignment's targets get no inlay hint |
| [`024.304`](024-deferred-review-findings-resolved.md#024304-the-gem-backed-check-is-silenced-by-any-class-body-call-the-parser-cannot-read) | fixed | 1.0.0 | The gem-backed check is silenced by any class-body call the parser c… |
| [`024.305`](024-deferred-review-findings-resolved.md#024305-one-name-six-modules-and-the-index-keeps-the-empty-one) | fixed | 0.3.2 | One name, six modules, and the index keeps the empty one |
| [`024.306`](024-deferred-review-findings-resolved.md#024306-the-0-3-0-record-states-as-measured-that-a-method-call-candidate-never-resolves-to-a-constant) | fixed | 0.3.2 | The 0.3.0 record states as measured that a `:method_call` candidate … |
| [`024.307`](024-deferred-review-findings-resolved.md#024307-the-capability-suite-s-own-fixtures-cannot-reach-six-shapes-the-release-found) | fixed | 0.3.2 | The capability suite's own fixtures cannot reach six shapes the rele… |
| [`024.308`](024-deferred-review-findings-resolved.md#024308-referenceresolver-resolve-states-no-contract-about-alignment) | fixed | 0.3.2 | `ReferenceResolver#resolve` states no contract about alignment |
| [`024.309`](024-deferred-review-findings-resolved.md#024309-the-quick-fix-e2e-example-asserts-that-the-result-parses-which-both-answers-do) | fixed | 0.3.2 | The quick-fix E2E example asserts that the result parses, which both… |
| [`024.310`](024-deferred-review-findings-resolved.md#024310-a-range-arity-reads-takes-0-1-argument) | fixed | 0.3.2 | A range arity reads "takes 0..1 argument" |
| [`024.311`](024-deferred-review-findings-resolved.md#024311-referencecandidate-s-comment-omits-a-field-four-readers-use) | fixed | 0.3.2 | `ReferenceCandidate`'s comment omits a field four readers use |
| [`024.312`](024-deferred-review-findings-resolved.md#024312-the-release-record-has-one-direction-of-the-ivar-split-and-not-the-other) | fixed | 0.3.2 | The release record has one direction of the ivar split and not the o… |
| [`024.313`](024-deferred-review-findings-resolved.md#024313-four-comment-lines-and-a-chain-sit-at-the-wrong-indentation) | fixed | 0.3.2 | Four comment lines and a chain sit at the wrong indentation |
| [`024.314`](024-deferred-review-findings-resolved.md#024314-a-comment-numbers-a-schema-bump-that-was-not-made) | fixed | 0.3.2 | A comment numbers a schema bump that was not made |
| [`024.315`](024-deferred-review-findings-resolved.md#024315-inlay-hints-label-block-parameters-and-no-release-note-says-so) | fixed | 0.3.2 | Inlay hints label block parameters, and no release note says so |
| [`024.316`](024-deferred-review-findings-resolved.md#024316-two-lines-each-drop-a-top-level-call-and-only-both-together-are-pinned) | fixed | 0.3.2 | Two lines each drop a top-level call, and only both together are pin… |
| [`024.317`](024-deferred-review-findings-resolved.md#024317-six-of-the-documentation-map-s-trigger-rows-have-nothing-enforcing-them) | fixed | 0.3.2 | Six of the documentation map's trigger rows have nothing enforcing t… |
| [`024.318`](#024318-a-workspace-directory-shaped-like-a-gem-path-would-be-attributed-to-a-gem) | open | 1.0.0 | A workspace directory shaped like a gem path would be attributed to … |
| [`024.319`](024-deferred-review-findings-resolved.md#024319-a-bare-name-no-signature-declares-is-still-read-as-the-one-gem-class-sharing-its-last-segment) | fixed | 1.0.0 | A bare name no signature declares is still read as the one gem class… |
| [`024.320`](#024320-no-check-knows-which-lock-guards-what) | open | 1.0.0 | No check knows which lock guards what |
| [`024.321`](#024321-a-stdlib-class-can-be-answered-about-but-not-judged-against-the-half-0-4-0-left) | open | 1.0.0 | A stdlib class can be answered about but not judged against — the ha… |
| [`024.322`](024-deferred-review-findings-resolved.md#024322-the-server-never-passes-bundle-context-so-gem-rbs-is-never-loaded-while-the-cache-fingerprint-hashes-the-lockfile-that-decides-it) | fixed | 1.0.0 | The server never passes bundle_context, so gem RBS is never loaded -… |
| [`024.323`](024-deferred-review-findings-resolved.md#024323-the-define-quick-fix-writes-a-file-that-does-not-parse-on-a-class-made-by-assignment) | fixed | 0.4.0 | The Define quick fix writes a file that does not parse, on a class m… |
| [`024.324`](024-deferred-review-findings-resolved.md#024324-rename-accepts-a-ruby-keyword-as-a-method-s-new-name-and-the-rewritten-call-sites-do-not-parse) | fixed | 0.4.0 | Rename accepts a Ruby keyword as a method's new name, and the rewrit… |
| [`024.325`](024-deferred-review-findings-resolved.md#024325-privacy-does-not-disclose-that-the-agent-forwards-the-user-s-own-application-output-to-the-log-channel) | fixed | 0.4.0 | PRIVACY does not disclose that the Agent forwards the user's own app… |
| [`024.326`](024-deferred-review-findings-resolved.md#024326-rename-changes-what-the-program-answers-in-four-ways-none-of-which-breaks-its-syntax) | fixed | 0.4.0 | Rename changes what the program answers in four ways, none of which … |
| [`024.327`](024-deferred-review-findings-resolved.md#024327-a-generated-method-macro-the-parser-read-is-reported-as-an-unknown-method) | fixed | 0.4.0 | A generated-method macro the parser read is reported as an unknown m… |
| [`024.328`](024-deferred-review-findings-resolved.md#024328-a-call-guarded-by-respond-to-is-still-reported-as-an-unknown-method) | fixed | 0.4.0 | A call guarded by respond_to? is still reported as an unknown method |
| [`024.329`](024-deferred-review-findings-resolved.md#024329-a-self-included-hook-doing-anything-but-base-extend-const-is-read-as-nothing) | fixed | 0.4.0 | A self.included hook doing anything but base.extend(Const) is read a… |
| [`024.330`](024-deferred-review-findings-resolved.md#024330-every-reference-to-a-workspace-constant-that-is-not-a-class-or-module-is-reported-unresolved) | fixed | 0.4.0 | Every reference to a workspace constant that is not a class or modul… |
| [`024.331`](024-deferred-review-findings-resolved.md#024331-2026-09-05-review-r16-the-current-protocol-document-disagrees-with-its-implementation) | fixed | 0.4.0 | 2026-09-05 review R16: The current protocol document disagrees with … |
| [`024.332`](024-deferred-review-findings-resolved.md#024332-2026-09-05-review-r14-rest-parameters-waive-required-arguments-during-overload-selection) | fixed | 0.4.0 | 2026-09-05 review R14: Rest parameters waive required arguments duri… |
| [`024.333`](024-deferred-review-findings-resolved.md#024333-2026-09-05-review-r12-the-watcher-glob-omits-rake-files-that-cold-indexing-includes) | fixed | 0.4.0 | 2026-09-05 review R12: The watcher glob omits rake files that cold i… |
| [`024.334`](024-deferred-review-findings-resolved.md#024334-2026-09-05-review-r08-method-rename-rejects-ordinary-bang-and-predicate-names) | fixed | 0.4.0 | 2026-09-05 review R08: Method rename rejects ordinary bang and predi… |
| [`024.335`](024-deferred-review-findings-resolved.md#024335-2026-09-05-review-r07-respond-to-exemptions-leak-across-classes-and-miss-explicit-self) | fixed | 0.4.0 | 2026-09-05 review R07: respond_to? exemptions leak across classes an… |
| [`024.336`](024-deferred-review-findings-resolved.md#024336-2026-09-05-review-r11-watcher-indexing-bypasses-the-cold-index-workspace-boundary) | fixed | 0.4.0 | 2026-09-05 review R11: Watcher indexing bypasses the cold-index work… |
| [`024.337`](024-deferred-review-findings-resolved.md#024337-2026-09-05-review-r01-cache-generation-pruning-follows-an-intermediate-symlink-outside-its-root) | fixed | 0.4.0 | 2026-09-05 review R01: Cache generation pruning follows an intermedi… |
| [`024.338`](024-deferred-review-findings-resolved.md#024338-2026-09-05-review-r04-cold-indexing-assigns-read-sequence-after-reading-stale-content) | fixed | 0.4.0 | 2026-09-05 review R04: Cold indexing assigns read_sequence after rea… |
| [`024.339`](024-deferred-review-findings-resolved.md#024339-2026-09-05-review-r03-keyword-completion-inserts-a-positional-argument) | fixed | 0.4.0 | 2026-09-05 review R03: Keyword completion inserts a positional argum… |
| [`024.340`](024-deferred-review-findings-resolved.md#024340-2026-09-05-review-r10-signature-locations-bypass-uri-escaping-and-posix-backslashes-are-rewritten) | fixed | 0.4.0 | 2026-09-05 review R10: Signature locations bypass URI escaping and P… |
| [`024.341`](024-deferred-review-findings-resolved.md#024341-2026-09-05-review-r02-renaming-a-parent-method-breaks-an-overriding-method-that-calls-super) | fixed | 0.4.0 | 2026-09-05 review R02: Renaming a parent method breaks an overriding… |
| [`024.342`](024-deferred-review-findings-resolved.md#024342-2026-09-05-review-r06-disk-diagnostics-can-overwrite-newer-results-and-a-deletion-clear) | fixed | 0.4.0 | 2026-09-05 review R06: Disk diagnostics can overwrite newer results … |
| [`024.343`](024-deferred-review-findings-resolved.md#024343-2026-09-05-review-r13-the-enabled-setting-is-read-only-during-activation) | fixed | 0.4.0 | 2026-09-05 review R13: The enabled setting is read only during activ… |
| [`024.344`](024-deferred-review-findings-resolved.md#024344-2026-09-05-review-r05-dependency-and-rbs-changes-do-not-republish-caller-diagnostics) | fixed | 0.4.0 | 2026-09-05 review R05: Dependency and RBS changes do not republish c… |
| [`024.345`](024-deferred-review-findings-resolved.md#024345-a-disk-result-is-dated-after-its-content-is-read-so-a-reindex-in-the-gap-gives-stale-content-a-fresh-generation) | fixed | 0.4.0 | A disk result is dated after its content is read, so a reindex in th… |
| [`024.R1`](#024R1-rails-specific-behaviour-has-no-explicit-boundary-roadmap-1-0-0) | open | 1.0.0 | Rails-specific behaviour has no explicit boundary (roadmap, 1.0.0) |
| [`024.R2`](024-deferred-review-findings-resolved.md#024R2-argument-type-checking-done-0-2-0) | done | 0.2.0 | Argument *type* checking (done, 0.2.0) |
| [`024.R3`](#024R3-feature-parity-roadmap-measured-against-pylance) | open | 1.0.0 | Feature parity roadmap, measured against Pylance |
| [`024.R4`](#024R4-only-one-platform-is-published-or-verified-roadmap-1-0-0) | open | 1.0.0 | Only one platform is published or verified (roadmap, 1.0.0) |
| [`024.R5`](024-deferred-review-findings-resolved.md#024R5-a-reopened-gem-class-still-looks-closed-done-0-1-7) | done | 0.1.7 | A reopened gem class still looks closed (done, 0.1.7) |
| [`024.R6`](024-deferred-review-findings-resolved.md#024R6-reading-an-instance-variable-that-is-never-assigned-done-0-2-0) | done | 0.2.0 | Reading an instance variable that is never assigned (done, 0.2.0) |
| [`024.R7`](024-deferred-review-findings-resolved.md#024R7-index-what-the-gems-actually-define-and-keep-it-fresh-roadmap-0-3-0) | done | 0.3.0 | Index what the gems actually define, and keep it fresh (roadmap, 0.3… |
| [`024.R8`](024-deferred-review-findings-resolved.md#024R8-completion-does-nothing-until-you-type-a-dot-done-0-2-0) | done | 0.2.0 | Completion does nothing until you type a dot (done, 0.2.0) |
| [`024.R9`](024-deferred-review-findings-resolved.md#024R9-this-register-outgrew-its-file-and-0-3-0-moves-it) | done | 0.3.0 | This register outgrew its file, and 0.3.0 moves it |
| [`024.R10`](#024R10-the-repository-is-closed-to-external-contributions-until-1-0-0-roadmap-1-0-0) | open | 1.0.0 | The repository is closed to external contributions until 1.0.0 (road… |

---

## 024.28 Rename refuses on a macro-declared method rather than editing it

```yaml
status: open
kind: defect
user-visible: yes
target: 1.0.0
```

**Area:** `core/lib/ovallsp/rename/planner.rb`
(`#uneditable_declaration`), `core/lib/ovallsp/index/declaration.rb`

`attr_accessor :name` declares `name` and `name=` at a symbol argument.
0.1.14 emitted a `WorkspaceEdit` that renamed every call site and left
the declaration behind, producing a file that does not run; 0.1.15
refuses instead, which is what `#prepare`'s own comment had always
claimed happened.

The reason reaches the Core log only. `prepare` answers `null`, so the
editor shows its own "cannot be renamed" message and never asks for the
edit; nothing in this codebase sends `window/showMessage`. The W4 row's
E2E example calls `textDocument/rename` directly and asserts an empty
edit set, so the refusal is verified and the *explanation* is not.

**This entry's Direction was wrong, and 0.2.16 tried it.** It read: give
the declaration a `name_location` covering its symbol argument "so
`attr_reader :name` can be rewritten to `attr_reader :title`", with the
`name=`/`name` asymmetry named as the hard half. `024.27` gave every
macro declaration exactly that `name_location`, and the rewrite is still
the wrong edit — for three of the five macro families that reach
`#add_generated_method` (`attr_*`, `enum`, `delegate`, against `scope`
and `define_method`), and for a
reason the asymmetry only hints at. **The macro's argument is source the
macro reads, not this method's identifier**, and rewriting it changes
whatever else that argument feeds:

- `attr_reader :name` reads `@name`. Rewriting the token gives a reader
  of `@title`, which nothing in the class assigns. Run on ruby 3.4.10:

      class W
        def initialize = @name = "n"
        attr_reader :title      # renamed from :name by hand
      end
      p W.new.title             # => nil
      p W.instance_methods(false)  # => [:title]

  That is worse than 0.1.14's failure, not better: the file still runs
  and answers `nil`. Section 0 ranks a wrong answer below no answer.
- `attr_accessor :name` declares `name` *and* `name=` from one token.
  Run on ruby 3.4.10, and pasted as it prints rather than as it reads —
  the order is the interpreter's, and an earlier draft of this entry
  tidied it into `[:name, :name=]`, which is the class of quiet
  inaccuracy the "paste the session" rule exists to catch:

      $ ruby -e 'class W; attr_accessor :name; end; p W.instance_methods(false)'
      [:name=, :name]

  One edit renames two methods while the plan holds one symbol's call
  sites, so every `w.name = x` breaks and nothing in the plan says so.
- `enum status: { active: 0 }` — **`active` is the label, not the
  stored value.** An earlier draft of this entry said "the *stored*
  value", and eight files and both languages repeated it. Driven
  against `activerecord 8.1.3.1` on ruby 3.4.10, over a sqlite3
  database in a `Dir.mktmpdir`:

      create_table(:orders) { |t| t.integer :status }
      class Order < ActiveRecord::Base
        enum :status, { active: 0, archived: 1 }
      end
      o = Order.create!(status: :active)
      p Order.statuses   # => {"active" => 0, "archived" => 1}
      p o.status         # => "active"
      p Order.connection.select_value("select status from orders")  # => 0

  The column holds `0`; `active` is the label mapped onto it. The
  refusal is still right, and for a *larger* reason than the draft
  gave: rewriting the label renames three things besides the
  predicate. Re-run with the label spelled `live` instead:

      p Order.statuses            # => {"live" => 0, "archived" => 1}
      p Order.respond_to?(:active)  # => false
      p Order.respond_to?(:live)    # => true

  — the scope, the `statuses` key, and what the attribute reads back.
- `delegate :name, to: :company` calls `company.name`. Run with
  `activesupport 8.1.3.1` on ruby 3.4.10:

      require "active_support/all"
      class Company; def name = "acme"; end
      class Order
        attr_reader :company
        def initialize = @company = Company.new
        delegate :nickname, to: :company   # the same line, name rewritten
      end
      Order.new.nickname
      # => NoMethodError: undefined method 'nickname' for an instance of Company

  **This paragraph said "under `prefix: true` the token is not even a
  substring of the generated name", and that is false.** `prefix:`
  prepends, so the token is always the tail. It was written as prose in a
  bullet list, believed for a review round, and caught by the round
  after — which is the second false claim in the same rewritten list, and
  the trigger for `024.220`'s session checker. Written as a session now,
  so something re-runs it:

      $ ruby -e '
      gem "activesupport"
      require "active_support/all"
      class Company; def name = "acme"; end
      class Order
        def company = Company.new
        delegate :name, to: :company, prefix: true
      end
      p Order.instance_methods(false).sort
      p "company_name".include?("name")
      '
      # => [:company, :company_name]
      # => true
      # ruby 3.4.10, activesupport 8.1.3.1

  Which does not change the conclusion — the token still names the
  *target's* method and rewriting it still breaks the delegation — only
  the reason given for it.

**So refusing is the end state for `attr_*`, `enum` and `delegate`**, and
0.2.16 makes the refusal say so. It had been claiming "there is no
identifier token to rewrite", which `024.27` made false; it now names the
argument's own position — `2:18` rather than the macro call's `2:3` on
`attr_accessor :name` — and says that rewriting it is not the same edit
as renaming the method.

**What is still open is narrow, and it is not what this entry used to
say.** Two shapes remain where the token *is* exactly the method's name
and nothing else depends on its spelling:

- `scope :recent, -> { … }` — the lambda never names the scope.
- `define_method(:calc) { … }` — the block never names the method.

Both are refused with the rest, and the reason is structural rather than
deliberate: `Rename::Planner` keys the refusal on
`Declaration#origin == :generated`, which is the same value for every
macro. Nothing reaching the planner says which one produced the
declaration, so it cannot separate the two shapes it could safely edit
from the three it must not.

**Direction:** carry that distinction on the declaration — whether its
`name_location` is an *exact* spelling of the method's name and the only
method that token declares — and let rename edit in place where it is.
`Declaration#origin` is the wrong carrier (`:generated` is a contract
three documents state); a separate field set at record time, where the
macro is known, is the shape. Deliberately **not** done in 0.2.16:
enabling rename for two macros is a new capability row, its E2E example,
two READMEs and two site pages, and the change set was a correction.
Retargeted from 0.2.16 to 0.3.0 for that reason.



**Retargeted to 0.4.0 in 0.3.0's closing sweep.** Refusing is already
the right answer; what this entry wants is the *reason* reaching the
user, and nothing here sends `window/showMessage` yet.

**Retargeted to 1.0.0.** 誤ったコード書き換えを防ぐ安全側の拒否動作（仕様通りの沈黙）であり、マクロ展開とメタプログラミング対応基盤を整える 1.0.0 で扱う。
## 024.38 `scope_at` copies the whole environment once per descent step

```yaml
status: open
kind: defect
user-visible: no
user-visible-note: >
  A cost, not an answer. It is quadratic in the number of locals in one
  scope, which real code keeps small -- 1.2ms at 100 locals, where the
  measurable curve starts. Recorded rather than fixed because the fix is
  in the inference core and the round that found it was already
  repairing the round before it.
target: 1.0.0
```

**Area:** `core/lib/ovallsp/local_inferencer.rb` (`locate`, `capture_scope`)

`locate` calls `capture_scope(env)` at the top of *every* step, and
`capture_scope` builds a new Hash of the whole environment. Only the last
one survives. 0.2.0 is what makes it matter: `PrefixCompletion#items`
calls `scope_at` for every bare-prefix completion, so this runs on the
request path per keystroke.

Measured by a reviewer, same document, 10 iterations, parse cache warm,
against `infer_at` on the same document and position as an in-process
reference:

| locals in scope | `scope_at` | `infer_at` |
|---|---|---|
| 50 | 0.24 ms | 0.03 ms |
| 100 | 1.17 ms | 0.04 ms |
| 200 | 3.93 ms | 0.10 ms |
| 400 | 14.78 ms | 0.19 ms |
| 800 | 56.10 ms | 0.36 ms |

Four times per doubling, bounded only by `max_steps: 5000`.

**Direction:** capture on *write*, not on step. Keep the `env` reference
and the self type, and materialise the snapshot at the moment the
environment is about to be mutated -- there are nine such sites and most
are on fresh child environments. Taking the snapshot at the end instead
is wrong: `x = <cursor>` would then see `x`, because
`LocalVariableWriteNode` assigns after descending into its value.

It wants `spec/meta/workspace_index_cost_spec.rb`'s treatment -- a
source assertion -- since reversing it changes no answer.

### Fixed in 0.2.16 — and the Direction above was aimed one level too deep

Re-measured first, at `8d39437`: the curve is the entry's, and the
captures were counted alongside it. **803 snapshots for 800 locals** —
so essentially every one of them came from a single site, the re-capture
after each statement in `#locate_in_statements`, and not from `#locate`'s
per-step capture at all. `#locate` descends only into the child holding
the cursor, so its captures are bounded by nesting depth.

That makes the fix local and provably answer-preserving: **only the last
pre-cursor statement's snapshot is ever read.** Every earlier one is
overwritten before anything can look at it, and nothing can read one in
between, because a statement that *contains* the cursor is strictly after
every statement that ends before it. So the loop takes that one and skips
the rest.

| locals | `scope_at` before | after | captures before | after |
|---|---|---|---|---|
| 50 | 0.418 ms | 0.169 ms | 53 | 4 |
| 100 | 1.773 ms | 0.109 ms | 103 | 4 |
| 200 | 3.610 ms | 0.156 ms | 203 | 4 |
| 400 | 13.664 ms | 0.624 ms | 403 | 4 |
| 800 | 52.851 ms | 0.695 ms | 803 | 4 |

`infer_at` over the same walk is the control and does not move: 0.032 /
0.080 / 0.133 / 0.238 / 0.454 ms before, 0.092 / 0.067 / 0.160 / 0.301 /
0.520 after.

**The Direction's "capture on write" was the wrong shape here.** Of the
ten sites that mutate an environment, most are inside `#eval_type` —
which `infer_at` walks too, so guarding them would have put the scope
machinery's cost on the path that wants none of it, and would have been a
guard at each of ten callers rather than at the thing guarded.

Answers were driven rather than reasoned about: `scope_at` at 25,782
positions over 842 files of activerecord/actionpack/activesupport 8.1.3.1,
before and after, **byte-identical** (`9a2bec91…`). The control that the
two sides ran different code is the table above, re-run on each.

Pinned by a **count**, not a timing threshold — a threshold on a shared
machine is a flake, and the count is the property that produced the
timing. `spec/ovallsp/local_inferencer_spec.rb`'s "snapshots once for the
statements before the cursor" reports 83 against 8 with the old guard
restored, and `pinned_mutations.yml` carries that mutation.

### Attempted in 0.2.16, measured unsound, and withheld

The change is exactly the one this entry asks for: capture only at the
last pre-cursor statement, since every earlier capture is overwritten
before anything can read it, and each copies the whole environment.

**It is not answer-preserving when the walk aborts.** The step budget or
any `StandardError` inside `eval_type` ends the walk part-way, and the
old shape had already captured at each earlier statement, so `scope_at`
answered with everything accumulated. The new one has captured nothing
until it reaches the last, so it answers with none.

Reproduced by a verifier at the **default** budget of 5,000 — no
production caller passes a smaller one — on a `db/seeds.rb` shape with
2,500 top-level statements:

    scope_at(..., line 3002).locals.keys
    before  ["admin"]   (steps=5001)
    after   []          (steps=5001)

Identical through 2,400 statements and diverging from 2,500, at two
steps per statement.

So the entry's reasoning — "every earlier capture is overwritten before
anything reads it" — is true of a walk that *finishes*, and the walk is
budgeted precisely because it may not. The direction is to keep a single
capture and make it survive the abort: capture on the way out rather than
at a chosen index, or have the abort itself publish what it has. Not
attempted here, because a review round is not where a new mechanism goes.

The rest of this cluster shipped; only this file was held back.

**Re-triaged in 0.2.17** (`024.276`). Nothing user-facing and nothing to do with gems: a per-descent copy of the whole environment inside a walk that is budgeted precisely because it may not finish. The Direction is to keep a single capture and make it survive the abort. Its own body says why it was held back — a review round is not where a new mechanism goes — which is an argument for a change set of its own, on the patch line.

### 0.2.18: the curve is real and no real code is on it

Re-measured, and the distribution measured for the first time.

```
  locals in one scope    scope_at
             10          0.021 ms
             50          0.272 ms
            100          0.874 ms
            200          3.645 ms
```

Quadratic, as recorded — 5x the locals for 13x the time, then 2x for
4x. And over **27,297 methods in 1,973 files** (four Rails gems plus
Ruby 3.4.10's stdlib):

```
  <10 locals   26,980   98.84%
  10-24           307    1.12%
  25-49             8    0.03%
  50-99             1
  100+              1     (rdoc's markdown.rb#_Code, 155)
```

**Two methods in the whole corpus** are past 50, and at 10 the call
costs 0.021ms. The entry's own note said "real code keeps small"; that
is now a number rather than a belief.

**And the obvious fix does not work.** `capture_scope` cannot store the
`env` by reference and build the Hash once at the end: `locate`
*mutates* `env` as it descends — its own comment says so — so a stored
reference would answer with the deepest scope's bindings at every
level. Capturing only where the descent stops is the shape, and it
trades a guarantee (whatever path `locate` takes, the last capture is
right) for 0.85ms on a method one corpus in two has.

Retargeted to 0.3.0, where the inference core's cost is `024.45`'s
subject anyway — and `024.45`'s profile says the time is in `SymbolId`
and the indexes, not here.


**Not taken in 0.3.0.** `capture_scope` on every descent step is on
the completion request path, and the entry's own table is the
measurement that justifies it (0.24 ms at 50 locals, growing). The
change is to capture at the final step rather than each one, which
is small -- but it is a hot path this release has not otherwise
touched, and 0.3.0 spent its measurement budget on the enumeration
family. Recorded rather than attempted so the next release starts
from the number rather than the title.

**Retargeted to 0.3.2 in 0.3.0's closing sweep.** Cost on the
completion request path. Nothing new is announced by making it
cheaper.

## Re-measured in 0.3.2, and the curve is where it was

Same shape as the table above, on this machine, `scope_at` over one
method with N locals:

    locals   0.3.2      as recorded
        10   0.021 ms   0.021 ms
        50   0.308 ms   0.272 ms
       100   0.686 ms   0.874 ms
       200   2.868 ms   3.645 ms

Unchanged within the noise of a laptop — and the two larger figures
are *lower* than the ones recorded, which is the direction that says
nothing has regressed rather than that anything improved.

Moved to 0.4.0 on the entry's own reasoning: the fix is in the
inference core, where an environment copied per descent step becomes
an environment shared and unwound. `docs/PUBLISHING.md` puts that
outside a patch, and 0.3.2 has already spent its measurement on the
entries it could finish.


**Retargeted to 1.0.0.** scope_at の環境複製コストは実測 0.02ms と極小であり日常的支障がないため、1.0.0 の AST 走査最適化で扱う。

**Retargeted to 0.4.1.** ROADMAP.md and Task 036 phase 0.4.1 for scope_at environment copying.

**Retargeted to 1.0.0.** 0.4.1 partial improvement: scope_at now materializes locals/ivars and Scope only on exit, including the budget-abort path, while capture_scope still copies env per statement. The quadratic environment-copy cost remains; reducing it without changing partial-scope answers is carried to 1.0.0. Task 065 records the implementation and validation limits.
## 024.39 `LocalInferencer` keeps per-request state, and 0.2.0 gave it a second thread

```yaml
status: open
kind: defect
user-visible: no
target: 1.0.0
user-visible-note: >
  No wrong answer has been produced. A reviewer ran 2,000 concurrent
  `infer_at` pairs and 400 `scope_at`/`infer_at` pairs in both size
  directions and got zero wrong answers, zero leaked locals and zero
  exceptions. What is recorded is that the reason it holds is not an
  invariant.
```

**Area:** `core/lib/ovallsp/local_inferencer.rb`, `core/lib/ovallsp/server.rb`

`@steps`, `@step_budget`, `@self_type_stack`, `@scope_capture`,
`@capturing_scope` and `@parse_cache` are instance state reset at the top
of each entry point. `publish_diagnostics` and `workspace_findings_for`
both hold `@index_mutation_mutex`, so those two are serialised — but
`hover_result` and `completion_result` do not take it, and 0.2.0 is the
release that put `analyze` on a background thread.

`@capturing_scope` is the sharpest edge: a background `infer_at` running
inside a foreground `scope_at` would call `capture_scope` and overwrite
the completion's answer with another document's locals.

What makes it safe today is that the GVL rarely preempts inside one walk.
That is a probability, not an invariant, and nothing states it.

**Direction:** the state belongs in a per-call object rather than on the
inferencer, which is also what would let `@parse_cache` be shared safely
instead of being the one piece of it that wants to be.

**Re-triaged in 0.2.17** (`024.276`). Per-request state on a shared object, safe today only because the GVL rarely preempts inside one walk — a probability, not an invariant, and nothing states it. Moving the state into a per-call object repairs an existing guarantee rather than adding one, so it is patch work.

### 0.2.18: recorded, and the cheap fix is measurably the wrong trade

Nothing new reproduces — the entry already records 2,400 concurrent
pairs with zero wrong answers, zero leaked locals and zero exceptions.
What it says is that the reason it holds is not an invariant, and that
is still true.

**The cheap fix is a mutex around `infer_at` and `scope_at`**, and it
serialises hover and completion against diagnostics — on the path
`024.45` measures at 3.0–5.4 seconds per analysis. That is the one place
in this server where a lock is most expensive, and buying an invariant
there with a keystroke's latency is the wrong way round.

The shape that works is per-request state threaded as arguments rather
than held on the instance, which is a rewrite of the inference core's
entry points. Retargeted to 0.3.0 with `024.45` and `024.38`, which are
the same core and the same rewrite.


**Not taken in 0.3.0, and it is the one here that is a correctness
hazard rather than a cost.** `@capturing_scope` and the rest are
per-request state on an object two threads reach since 0.2.0 put
`analyze` on a background thread. Nothing in this release made it
likelier or safer. It wants either per-call state or a lock, and
both are changes to how the inferencer is entered rather than to
what it computes -- which is why it is recorded here rather than
pushed at from the side during a review loop.

**Retargeted to 0.3.2 in 0.3.0's closing sweep.** Per-request state
on an object two threads reach is a correctness repair, and announces
nothing.

## Not attempted in 0.3.2: the same file as `024.38`, and it should be touched once

Per-request state on a long-lived object is the same class of change
as `024.38` and lands in the same file. Attempting one without the
other would mean touching `LocalInferencer`'s lifecycle twice, and
`048`'s record — eight restructurings of working code proposed, every
one measured worse — is the argument for doing it once, deliberately,
with a corpus on both sides. Moved to 0.4.0 alongside `024.38`.


**Retargeted to 1.0.0.** LocalInferencer の並行性・リクエスト別状態管理は、日常的誤答が非再現であり、1.0.0 のスレッドモデル再構築で扱う。

**Retargeted to 0.4.1.** ROADMAP.md and Task 036 phase 0.4.1 for LocalInferencer per-request state and concurrency.

**Retargeted to 1.0.0.** 0.4.1 partial improvement: begin_request centralizes initialization, including scope entry before offset/parse failure. LocalInferencer still owns mutable request instance variables; no independent request context or general thread-safety guarantee was added. The outer Server lock remains for semantic requests. Full state isolation is carried to 1.0.0; see task 065.
## 024.45 Re-analysis after a keystroke is seconds on a large file, against a stated 300 ms

```yaml
status: open
kind: defect
user-visible: yes
target: 1.0.0
```

**Area:** `core/lib/ovallsp/server.rb` (`#reindex`, `#publish_diagnostics`,
called synchronously from `#handle_did_change`),
`core/lib/ovallsp/workspace_index.rb`, `core/lib/ovallsp/diagnostics/engine.rb`

Measured as the difference between a run with five `didChange`
notifications and one with none, so the one-off RBS load cancels:

| file | lines | per-edit re-analysis |
|---|---|---|
| `uri/generic.rb` | 1,592 | 4.31 s |
| `net/http.rb` | 2,574 | 2.06 s |
| `rubygems/specification.rb` | 2,666 | 5.25 s |

Super-linear: a synthetic file at 506 lines costs 0.10 s and at 16,006
lines 23.7 s. `ParserService#summarize` is about 19 ms of it; the rest is
reference resolution and the diagnostics engine.

`docs/design/docs/01-product-requirements.md` states `p95 <= 300ms` for
single-file re-analysis, so this is seven to seventeen times over on
files an ordinary Rails application contains. The Core answers one
request at a time, so hover, completion and signature help queue behind
every keystroke.

**Not a 0.2.1 regression** -- `main` measures 4.86 s on
`specification.rb` against 0.2.1's 5.17 s. It is recorded now because
nothing recorded it: `KNOWN_LIMITATIONS` had no mention of latency or
file size in either language, so the product shipped a numeric
requirement it misses by an order of magnitude with no limitation row.

**Direction:** the requirement is about *re-analysis*, and the Server
does it on the dispatch thread inside `didChange`. The two halves are
debouncing (which `024.41` also wants, for a different reason) and
incremental re-analysis of the edited region rather than the file. Both
are their own task; neither belongs in a patch.

**Re-triaged in 0.2.17** (`024.276`). This one is a published requirement the product misses by an order of magnitude, with no limitation row — which makes it exactly the class 0.2.x exists to clear: something the project said it did and does not. Its own body's "neither belongs in a patch" is an argument about size, not about kind, and size is a reason for a change set of its own rather than for a capability release. Travels with `024.57`, which holds the rolled-back half of the same work.

### Re-measured in 0.2.18, and one of the measurements was wrong

**The table above no longer describes this tree, and the first attempt
to say so measured the wrong thing.**

Driven through the real Server, five `didChange` against a baseline with
none — the method this entry's own table used — the per-edit cost came
out at 0.007–0.061 s and looked like a fix. **It was not.** Since 0.2.10
five edits with no read between them coalesce into *one* analysis, and
the baseline run already performs one on `didOpen`, so the difference
between them is close to zero whatever an analysis costs. It measured
the coalescing.

Measured where the cost actually is — one `summarize` plus one
`analyze`, on a warm stack, five repeats, at `ecdb4e6`:

| file | lines | summarize | analyze |
|---|---|---|---|
| `uri/generic.rb` | 1,592 | 0.008 s | 4.96 s |
| `net/http.rb` | 2,574 | 0.010 s | 3.53 s |
| `rubygems/specification.rb` | 2,594 | 0.025 s | 5.41 s |

So `summarize` is 0.2–0.7% of it, as this entry said, and **a single
re-analysis is 12–19x the stated 300 ms p95** — worse than the 2.06–5.25 s
recorded when this entry was written. `:safe` mode, which is what a
default user runs, costs the same as `:standard`.

### What was fixed here, and what it bought

`Signatures::Environment`'s own header said definitions are "built
lazily per symbol_id and memoized". The memo was
`@method_cache[symbol_id] ||= build_signature_method(symbol_id)`, and
**`||=` does not remember a `nil`** — which is the answer for every name
a type does not declare, and therefore the answer to almost every
question the undefined-method check asks. Counted over one `analyze` of
`net/http.rb`: **76,365 definition builds for 42 distinct
(type, singleton) pairs**, 62,644 of them `::HTTP`'s singleton side.

Two memos now: `#method_signatures` remembers a `nil`, and
`#build_definition` is keyed by (type, singleton) rather than by symbol,
so a *second* absent name on one owner no longer rebuilds it.

**It bought about 10%** — 4.96 → 4.42, 3.53 → 3.02, 5.41 → 5.38 — which
is what the profile predicted and less than the count suggested. RBS's
own `DefinitionBuilder` was absorbing most of those 76,365 calls; what
they cost was the call, not the build. Recorded because the inference
"76,365 calls must be the cost" was wrong and the profile was right.

### Re-measured in 0.4.0, and two memos took half of it

**The numbers had got worse, not better.** One `analyze`, warm stack,
three repeats, median, `mode: :safe` -- the same shape as 0.2.18's
measurement above:

| file | lines | 0.2.18 | 0.4.0 before | 0.4.0 after |
|---|---|---|---|---|
| `net/http.rb` | 2,608 | 3.53 s | 8.51 s | 3.96 s |
| `uri/generic.rb` | 1,592 | 4.96 s | 26.61 s | 10.87 s |
| `rubygems/specification.rb` | 2,594 | 5.41 s | 24.14 s | 12.02 s |

The middle column is this tree at `bb1c450`, so the releases between
0.2.18 and here made it two to five times slower and nothing was
measuring it. That is its own finding and is the reason this section
exists rather than a note in a commit message.

**Two memos, each keyed to a generation and cleared by every mutation.**
Sampled first rather than guessed at -- the profile below still held, and
`workspace_index.rb`'s `to_s`/`each`/`split`/`lambda` were the top four:

- `WorkspaceIndex#resolve_type_symbol_locked`, keyed by the written name.
  `#ordered_symbol_ids` does a `select` and a `sort_by` whose key calls
  `#to_s` three times per candidate, and one file resolves the same
  handful of names over and over. 8.51 -> 5.20, 26.61 -> 14.99,
  24.14 -> 15.96.
- `HierarchyIndex#ancestors`, keyed by `[name, singleton]`. Each question
  rebuilt the whole chain, its `AncestorEntry`s and the `dedupe_named`
  pass over them. 5.20 -> 3.96, 14.99 -> 10.87, 15.96 -> 12.02. Its
  `gem_index=` clears too: swapping the gem index changes chains without
  bumping the generation.

**Still 13-36x the stated 300 ms**, so this entry stays open. What the
measurement establishes is that the cost is in *repeating* work rather
than in any one answer, which is the direction the next attempt should
take -- and that a profile, not a count, is what found it, for the third
time in this entry.

### The latency this entry's own condition asks for, measured

The 2026-09-05 critical review's R15 asked for two numbers this entry had
never produced: **the wall clock from a save to its diagnostics**, and
**what a hover waits while that is in flight**. A follow-up review's
verdict on R15 was "not met -- acceptance not demonstrated", and it was
right: everything above measures `analyze` in isolation, which is the
cost and not the latency.

Driven through the real Server -- one open buffer, warmed, then one
`didChange` plus the settle drain, and a `hover` issued on another thread
while that runs:

| file | lines | save -> publish | hover during it |
|---|---|---|---|
| `net/http.rb` | 2,608 | 4.22 s | 4.33 s |
| `uri/generic.rb` | 1,592 | 11.25 s | 12.79 s |

So the answer to "does the analysis block the editor" is **yes, for its
whole duration**. `#with_index_snapshot` is `@index_mutation_mutex`
held around the block, the dispatch loop wraps *every* request in it
(hover, completion, definition, signature help, rename -- 19 sites), and
`#publish_diagnostics` wraps the whole analysis in the same lock. A hover
landing in that window queues behind it.

**The first version of this measurement said 0.000 and was wrong**, which
is worth recording because the mistake is easy: it called `#hover_result`
directly, and the lock is taken by the *dispatch loop* one level above.
Bypassing the lock measures the hover's own work, which is microseconds,
and says nothing about the wait.

`docs/design/docs/01-product-requirements.md` states `p95 <= 300ms` for
single-file re-analysis. Save-to-publish is 14-37x that, and the hover
wait is the same figure -- the two are one number, because the analysis
is the only thing in the interval.

### Where the time actually is, for whoever takes this

Sampled at `ecdb4e6`, 4.3M samples over three analyses of `net/http.rb`,
attributed to the deepest frame inside this project's own `lib`:

```
   7.5%  workspace_index.rb   String#to_s
   6.2%  hierarchy_index.rb   dedupe_named
   5.5%  index/symbol_id.rb   SymbolId#initialize
   5.1%  workspace_index.rb   String#split
   4.2%  workspace_index.rb   Array#each
   3.6%  workspace_index.rb   Kernel#lambda
   3.5%  hierarchy_index.rb   AncestorEntry#identified?
   3.5%  index/symbol_id.rb   SymbolId.qualify_owner
   3.3%  index/symbol_id.rb   core#hash_merge_kwd
```

Roughly **half the time is constructing and hashing `Index::SymbolId`s
and scanning the two indexes**, and the `String#split`/`#to_s`/
`qualify_owner` share says the same names are being taken apart and put
back together on every lookup. There is no single hotspot to remove;
what the shape suggests is that an identity computed once should not be
recomputed per query, which is `024.230`'s neighbourhood rather than a
hunk in this one.

**Stays open**, with the numbers above rather than the ones it was
written with.
### 0.2.18: the published numbers were the discredited ones, and 710,425

**What shipped to users was the measurement this entry had already
retracted.** `KNOWN_LIMITATIONS` said 2.1 s and 5.3 s in both
languages, from 0.2.1 to 0.2.17 — the five-`didChange`-minus-none
method the section above records as measuring the coalescing rather
than the analysis. The retraction was written into the register and
never carried to the document, which is `CLAUDE.md`'s "a revert is the
change most likely to leave documentation behind" arriving through a
correction instead of a revert.

Corrected in both languages, with the method named and the old numbers
explained rather than silently replaced. Re-measured here, one
`analyze` on a warm stack, median of five:

| file | lines | before | after |
|---|---|---|---|
| `uri/generic.rb` | 1,592 | 4.094 s | 3.911 s |
| `net/http.rb` | 2,574 | 2.838 s | 2.688 s |
| `rubygems/specification.rb` | 2,594 | 4.971 s | 4.744 s |

### What the 5% came from, and why it is only 5%

`Index::SymbolId.qualify_owner` is now memoised. Counted, not inferred:
one `analyze` of `net/http.rb` calls it **1,961,027 times for 385
distinct inputs**, and every call allocated a `"::#{...}"`. Removing
two million allocations bought **4.5–5.3%**.

That is the second time this entry has recorded the same lesson — the
`Environment` memo above removed 76,365 redundant builds and bought
10%. A call count says how often something happens, not what it costs,
and both times the profile was right and the count was not.

Three notes for whoever takes this further, each measured here:

- **710,425 `SymbolId` constructions for one 2,574-line file** — 276
  per line. That is the shape of the problem: the same identities are
  rebuilt per query rather than computed once, which is what this
  entry's profile section already concluded and what the count now
  quantifies.
- `%i[class module]` in `SymbolId#initialize` is reallocated on every
  one of those constructions, and a frozen constant is 28% faster on
  that line. At 710,425 calls it is about **7 ms** of 2,688 — *not*
  taken, because `CLAUDE.md` records that 0.1.12 lost a round to logic
  moved into this exact constructor, and 7 ms does not buy that risk.
- The memo's cache is keyed by the argument, so `"Widget"` and
  `"::Widget"` are two entries. Unifying them means running
  `delete_prefix` on every call to find the key, which is the
  allocation the memo removes, paid on the fast path to buy an
  identity nothing asks for. The spec was **written asserting the
  unified form and corrected** — it was a wish, not a requirement.

**Stays open.** 2.7 s is still nine times the stated 300 ms, and the
direction is unchanged: an identity computed once rather than per
query, plus incremental re-analysis. What 0.2.x owed here was that the
published figure be true, and that is what was paid.
**Target moved to 0.3.0.** It said 0.2.18, and this release's own
section above concludes the opposite: 2.7 s is nine times the stated
300 ms and the direction is an identity computed once rather than per
query — 710,425 constructions for one file is a lookup path, not a
hunk. Leaving `target: 0.2.18` would assert a resolution the entry
itself argues against, which is the shape `024.276` records. What
0.2.x owed was that the published number be true, and that is paid.
Travels with `024.38` and `024.121`, which are the same measurement
from the other two sides.




**Not taken in 0.3.0**, and the entry's own numbers are why it is not
a review-round hunk: the cost is super-linear and
`ParserService#summarize` is 19 ms of it, so the rest is reference
resolution and the index. 0.2.18 measured the same shape from the
other end -- 710,425 method identities built for one 2,574-line file
-- and recorded that fixing it is a change to how the index is
queried. Nothing in 0.3.0 moved that.

**Retargeted to 0.3.2 in 0.3.0's closing sweep.** Re-analysis cost
against a stated budget. 0.2.18 moved the same measurement 5% and
shipped as a patch.

**Retargeted to 0.4.0.** Re-measured twice on a quiet machine, and the number is far worse than the entry carried: 10 keystrokes into a 4,662-line file take 525.9s to go quiet (521.6s on the first run, with a stray process pinning a core -- so that was not the cause), 51 publishes for 10 edits, hover median 0.124s and max 16.1s. The entry's own profile says why a patch cannot hold it: roughly half the time is constructing and hashing Index::SymbolId across the two indexes, with no single hotspot to remove, and the direction it names -- an identity computed once rather than per query -- is 024.230's neighbourhood and a release of its own. docs/PUBLISHING.md puts a change of that size outside the patch line. Moved with the measurement rather than with an estimate.

**Retargeted to 1.0.0.** 解析の正答性に関わる誤答ではなく性能課題であり、インデックス差分更新と非同期ワーカー再設計を行う 1.0.0 で扱う。

**Retargeted to 0.4.1.** ROADMAP.md and Task 036 phase 0.4.1 for re-analysis latency on large files.

**Retargeted to 1.0.0.** 0.4.1 partial improvement: Engine checks share an analysis-local parse/receiver memo; WorkspaceIndex and HierarchyIndex retain memos on replacements with unchanged relevant inputs. SymbolId construction, file-level analysis and synchronous dispatch remain. Cooperative cancellation and the starvation rule were not implemented. The relayed hover observation is not an edit-to-publish p95; the 300ms target is unverified and remains open toward 1.0.0. Task 065 records the bounded parse-count reproduction and measurement limits.
## 024.62 Two per-file stores are separated by nothing but their payload

```yaml
status: open
kind: defect
user-visible: no
user-visible-note: >
  Nothing is wrong in the tree today. Every call site was checked and
  each one is currently correct, so no answer the engine gives is
  affected. What is recorded is that the correctness rests on four
  call sites each remembering a different subset, rather than on the
  structure — a hazard for the fifth, not a fault in the fourth.
target: 1.0.0
```

**Area:** `core/lib/ovallsp/semantic/hierarchy_index.rb`,
`core/lib/ovallsp/semantic/generated_method_index.rb`,
`core/lib/ovallsp/server.rb`, `core/lib/ovallsp/cold_indexer.rb`

`HierarchyIndex` and `GeneratedMethodIndex` are updated by the same
trigger, inside the same mutex block (`Server#apply_file_summary`), keyed
by the same thing, and built from the same `FileSummary`. They differ in
the type of fact they hold and in nothing else. No reason for the
boundary is stated anywhere, and none is apparent.

The comparison is what makes it visible: the other stores in this layer
are separated by something that *forces* it.

- `ReferenceIndex` cannot be written when a file arrives at all — a
  reference resolves only once every file's declarations are known, so it
  is rebuilt asynchronously behind a dirty token, and the token is checked
  against the semantic generation before the result is installed.
- `MethodSummaryStore` is keyed by symbol and invalidated by walking a
  dependency graph, because a method's return type depends on methods in
  other files. Per-file eviction would discard the wrong entries.
- `GenericRuleRegistry` is not shared state at all: `LocalInferencer`
  builds one in its own constructor and nothing writes to it afterwards.
  It has no mutex and needs none. (Plugin-contributed generic rules are
  collected by `Plugins::StaticContext` and never installed — its own doc
  says so.)

So three of the four separations in this layer are load-bearing and one
is not.

The mechanism itself is also copied. Four stores implement "map keyed by
uri, one writer, mutex, wholesale replace, bump a generation"
(`WorkspaceIndex`, `HierarchyIndex`, `ReferenceIndex`,
`GeneratedMethodIndex`), and the mutex-plus-generation half of it recurs
in at least three more (`Observation::Store`, `Routes::RouteRegistry`,
`Signatures::Environment`) keyed by something other than a uri. Each
copy's own doc comment points at the others as precedent, which is how
seven of them came to exist without the shape ever being extracted.

**Why it is not a defect today.** The update calls are spread across
several sites, each touching a different subset, and each is currently
right for its own reason rather than by construction:

| site | touches | why it is safe |
|---|---|---|
| `ColdIndexer#index_file`'s direct path | workspace + hierarchy only | unreachable from `Server`, which always supplies `on_summary` and routes to `#apply_file_summary` |
| `Server#apply_file_summary` | all four (references via a dirty mark) | the complete path |
| `Server#remove_index_contribution` | all four | the complete path |

One of those is safe because of a fact about its *caller*, not because of
anything the stores enforce. A fourth writer added without noticing would
be the failure.

*A fourth row stood here until 0.2.16: `Server#apply_plugin_context`, the
one that touched three stores and skipped the generated-method write on
an empty fact list. It went with the plugin subsystem. The entry is
otherwise unchanged and open — the boundary question is what it is about,
and one fewer writer does not answer it.*

**Direction.** Not "merge the two" by default — the question is which of
the two shapes below is right, and that is the work:

1. one per-uri store holding several kinds of fact, which the layer's
   readers ask for what they need; or
2. one aggregation type the existing stores are built from, leaving the
   four separate but removing the seven hand-written copies of the
   mechanism.

(2) is the smaller change and does not answer the boundary question; (1)
answers it and touches every reader. Whichever is chosen, `CLAUDE.md`'s
caution from 0.1.12 applies: moving rules into a type's `initialize` is
not free, and a module function the callers invoke is usually the cheaper
form of "one place that knows the rule".

**How it was found:** not by a review round. It surfaced while writing an
architectural walkthrough of the codebase, in which all five stores in
this layer were described as sharing one update discipline. That
description was wrong — two of the five do not — and checking why
produced this entry. Worth noting as a method: describing the design to
someone who has not read it is a different probe from reviewing a diff,
and it found something eight rounds of review over this layer had not.

**Re-triaged in 0.2.17** (`024.276`). Two per-file stores in one layer with different update disciplines and nothing saying so. Internal, and worth keeping for how it was found: describing the design to someone who has not read it turned this up where eight review rounds over the same layer had not.

### 0.2.18: this is `048`'s question, and `048` answered it

The entry's own note is the disposition: "Nothing is wrong in the tree
today. Every call site was checked and each one is currently correct."
What it records is a hazard for the fifth call site.

`048` audited ten subsystems for exactly this and produced eight
proposals; **every one failed measurement**, four would have made the
product worse, and the headline consolidation came out at +3 net lines
after the compensations it needed. `CLAUDE.md` draws the rule from that:
applied to code that works, a consolidation is an ordinary change with
an ordinary change's obligations, and the measure is places that must
agree rather than lines.

Two stores updated in one mutex block from one `FileSummary` are two
places that must agree — so the direction is right. What is missing is
a measurement showing the merged shape is not a third place, and this
release has no corpus that would show it. Retargeted rather than
attempted on the strength of the idea.


**Not taken in 0.3.0.** Merging `HierarchyIndex` and
`GeneratedMethodIndex` is a consolidation, and `048` measured eight
of those in this tree: every one failed, four would have made the
product worse, and the headline came out at +3 net lines. `CLAUDE.md`
records the measure as *places that must agree*, not lines -- these
two are updated in one mutex block from one summary, so nothing
currently disagrees. Recorded as an unexplained boundary, which is
what it is, rather than acted on.

**Retargeted to 0.3.2 in 0.3.0's closing sweep.** A boundary with no
stated reason is refactoring, and `048` measured that eight such
proposals in this tree all failed.

## Not attempted in 0.3.2: a simplification carries an ordinary change's obligations

Two per-file stores that differ only in payload is a real
duplication, and merging them is exactly the shape `048` measured
eight times and rejected eight times: a restructuring of code that
works, where the count that matters is places that must agree rather
than lines. It is not that this one is wrong — it is that a
simplification of working code carries an ordinary change's
obligations, and a patch release whose measurement is already spent
is the wrong place to take them on. Moved to 0.4.0.


**Retargeted to 1.0.0.** ユーザー向けの機能誤答ではなく内部データ構造のクリーンアップ負債であるため、1.0.0 のアーキテクチャ整理で扱う。

**Retargeted to 0.4.1.** ROADMAP.md and Task 036 phase 0.4.1 for file store update boundary coordination.

**Retargeted to 1.0.0.** 0.4.1 partial improvement: ColdIndexer no longer conditionally writes HierarchyIndex or invokes on_indexed; production multi-store updates use the Server on_summary facade. The no-sink WorkspaceIndex-only path remains for benchmarks and walker specs. Store classes were not physically unified and a mandatory sink was not introduced. The remaining update-contract consolidation is carried to 1.0.0; see task 065.
## 024.71 One mutable Rails fixture is shared by every worker, so the suite cannot be parallelised

```yaml
status: open
kind: defect
user-visible: no
user-visible-note: >
  Nothing an editor user sees. The suite runs serially today and is
  green that way; what the shared fixture costs is the ability to run
  it any other way, which is a contributor and CI cost.
target: 1.0.0
```

**Area:** `core/spec/fixtures/rails_real` (its `db/*.sqlite3`, `tmp/`
and `.bundle`), `core/spec/integration/real_rails_spec.rb`,
`core/spec/e2e/capabilities_spec.rb`

The suite's cost is not its size. Measured at `4f19c67` on
darwin-arm64 / Ruby 3.4.10, over a full run of 1,964 examples taking
172s wall (example time is 99% of wall, so this is not load
overhead):

- **1,125 examples — 57% of the suite — take under 10ms each and
  total 0.3 seconds between them.**
- The ten slowest examples are **45%** of all example time; the
  slowest single one is **20.9s**, 12% of the whole suite on its own.
- By file: `e2e/capabilities_spec.rb` is **65.1s (38%)**, then
  `agent_process_manager_spec.rb` 10.3s, `integration/real_rails_spec.rb`
  9.5s, `server_rails_invalidation_spec.rb` 9.4s. The top entries all
  spawn real processes and wait on them — the diagnostics examples
  (G6–G14) wait for a Rails Runtime Agent to come up.

So parallelism is the lever, and it works — measured, with the example
count as the control on both sides:

| arrangement | wall | speedup | examples | result |
|---|---|---|---|---|
| serial | 172s | 1.0x | 1,964 | 0 failures |
| 3 workers, by file | 67s | 2.6x | 1,964 | 0 failures |
| 8 workers, by example | 24s | 7.2x | 1,964 | **1 of 3 runs failed** |

Two ceilings, both structural. **By file it stops at 2.6x** — a fourth
worker buys nothing, because `capabilities_spec.rb` is one 65.1s file.
**By example it stops near 8x**, at the 20.9s of the single slowest
example.

**The blocker is the fixture, not the harness.** One run in three at
eight workers failed `real_rails_spec.rb:544` ("uses the fixture's own
Gemfile, not the parent's genuine BUNDLE_GEMFILE") with
`user_email_column` nil — the app's schema query returning nothing.
That example passes 3 of 3 run on its own, and the full suite passed 3
of 3 serially the same day, so it is contention rather than an
inherently flaky example: every worker drives the same
`core/spec/fixtures/rails_real`, whose sqlite database and `tmp/` are
shared mutable state.

The 3-worker run passed, but that is not evidence of safety — it puts
`capabilities_spec` and `real_rails_spec` in different workers, both
touching Rails at once, so it has the same hazard at a lower rate. One
green run does not distinguish safe from lucky.

**Direction:** isolate the fixture per worker before adding any
parallel runner — a copy of `rails_real` per worker, or at minimum a
worker-scoped database path and `tmp/`. With that done, no gem is
required: distributing `file:line` locations by measured runtime is
what produced the 24s figure above. Note when doing it that 42
locations hold more than one example each (table-driven `it`s sharing
a line, the largest being 47 at
`server_word_at_cursor_spec.rb:71`), so a splitter must weight and
assign whole locations — the first attempt here did not, ran 2,991
examples instead of 1,964, and its timing meant nothing.

Worth it because CI's Core job is 5m34s today and this is most of it;
the same measurement says a fixture-isolated 8-way split lands near a
minute.

**Re-triaged in 0.2.17** (`024.276`). One mutable Rails fixture shared by every worker, so the suite cannot be split safely. Test infrastructure — it changes nothing a user meets and adds no capability. The first attempt at a splitter ran 2,991 examples instead of 1,964 because it split by example rather than by location, which is recorded here so the next one weights whole locations.

### 0.2.18: a contributor cost, and the release line is the wrong place for it

Nothing an editor user meets, which the entry says. What it costs is the
ability to run the suite any way but serially — and the suite is now
2,866 examples at roughly ten minutes, run twice per change set in this
release alone.

That cost is real and it is *this project's*, not the product's. Giving
each worker its own `rails_real` means copying a booted Rails app's
`db/`, `tmp/` and `.bundle` per worker, which is minutes of setup to
save minutes of run — a trade that needs measuring before it is made,
and measuring it needs the parallel runner that does not exist yet.

Retargeted to 0.3.0. It is on the list of things that make the loop
faster, not on the list of things that make a released claim true, and
0.2.x is the second list.


**Retargeted to 0.3.2 in 0.3.0's closing sweep.** The suite's own
fixture. It bit a 0.3.0 measurement, which is exactly the cost the
entry describes, and fixing it announces nothing.

## Driven in 0.3.2: the two suites already run concurrently, and the fixture does not move

The entry names `db/*.sqlite3`, `tmp/` and `.bundle` as what a second
worker would collide on. Measured against the fixture as it stands —
23 files, and `db/` holds none:

    real_rails_spec.rb and capabilities_spec.rb, started together
      real_rails    19 examples, 0 failures
      capabilities  95 examples, 0 failures
      fixture       byte-identical before and after

Serially, each of them alone leaves it byte-identical too. So the
*persistent* half of the hazard is gone: `capabilities_spec` copies the
fixture per run (`FileUtils.cp_r` into a per-pid tmpdir) and 0.3.1 gave
the suite its own `XDG_CACHE_HOME`, which between them moved the two
things a run used to write.

**This does not close the entry, and the difference is worth stating.**
Two workers agreeing on the end state is not the same as two workers
being safe: what was shown is one pairing, once, on one machine. The
entry's own lever — 3 workers by file, 172s to 67s — was measured
against a suite that has since grown by half again, and nothing here
re-measured *that*. What has changed is that the reason to expect
breakage is weaker than when it was written, so the next attempt starts
from an experiment rather than from an assumption.

**A measurement error worth recording**, because it nearly became the
finding: the first comparison hashed `shasum` output that carries each
file's *path*, so the backup copy and the original differed for having
been in different directories and it read as MUTATED. Compare contents,
from inside each root, or the paths are what is being compared.


**Retargeted to 1.0.0.** 並列テストワーカーにおける Rails フィクスチャ共有問題は、1.0.0 の CI/テスト基盤分離で扱う。

**Retargeted to 0.4.1.** ROADMAP.md and Task 036 phase 0.4.1 for Rails test fixture isolation and parallelization.

**Retargeted to 1.0.0.** 0.4.1 partial improvement: minimal Rails fixtures are copied per example; the real Rails integration file is now parallel-enabled. RealRailsFixture already isolated its application and DB. Capabilities and minimal process suites retain serial metadata, and CI uses one worker. The resources labels do not implement resource scheduling; a full worker/seed performance matrix and remaining serial-resource verification are carried to 1.0.0. Task 065 records suite evidence separately from speedup claims.
## 024.121 Nothing measures how much of this tree no test would notice changing

```yaml
status: open
kind: defect
user-visible: no
user-visible-note: >
  Nothing an editor user meets directly. What it costs is that a
  behaviour can be broken silently, which every user-visible entry in
  this register that began "and no test noticed" was downstream of.
target: 1.0.0
```

**Area:** `scripts/check_pinned_mutations.rb`, `scripts/hunk_sweep.rb`,
`.github/workflows/ci.yml`

Three review rounds in a row, across three releases, have found an
example that could not fail under the change it was written to guard
against. The maintainer's question — *can this be made structurally
impossible to miss, rather than found again next time?* — is the right
one, and the honest answer is that two of the three layers exist and the
third does not.

**Layer 1, per change set: `hunk_sweep.rb`.** Reverse-applies each hunk
of a change set and requires something to fail. Exists, `CLAUDE.md`
requires it. Covers *changed* lines only, is run by hand, and has a
recorded blind spot: reverting a hunk that adds a whole method removes
its only call site too, so the decisions inside it are never exercised.

**Layer 2, per commit: `check_pinned_mutations.rb`.** Added in 0.2.12.
An example that claims to distinguish two behaviours names the mutation
it claims to catch, and CI applies it and requires the failure. This is
the layer that makes a *stated* claim unable to be false — and it caught
a dead clause on its first working run.

**It is opt-in, and that is the gap.** A decision nobody thought to add
to the manifest is exactly as unprotected as before. Layer 2 turns "a
reviewer might notice the comment is wrong" into "the comment cannot be
wrong", which is real, but it does not turn "someone must think of it"
into "nobody has to".

**Layer 3, periodic and missing: every behavioural line, no manifest.**
Mutate each one mechanically — flip a boolean, drop a guard, swap a
comparison — and require some example to fail. That is ordinary mutation
testing, and it is the only form that needs nobody to remember anything.

Its cost is why it is not layer 2: a 2,276-example suite at roughly three
minutes, times thousands of mutants, is hours rather than minutes. So it
does not gate a commit. It runs on a schedule, and **what gates is a
ratchet**: the surviving-mutant count is recorded in the tree, CI fails
if a change makes it worse, and lowering it is the only edit allowed.
That is what converts "someone should look" into "the build says no",
and it is the same shape as the `<!-- measured: -->` markers this
register already uses — a number that is derived rather than typed, and
may only move one way.

Two things to settle when it is built, both learned the expensive way
here: run it on a schedule and never beside another tree-mutating run
(`026`), and seed the ratchet from a measured run rather than a guess,
because a number recorded from one run of a load-dependent quantity is
`040`'s own correction.

`024.71` is a precondition worth naming: at three minutes serial the
periodic run is hours, and the fixture isolation that entry describes
takes the suite to about a minute, which takes this from overnight to
lunchtime.

**Re-derived during 0.2.16 and left open deliberately.** The census
above still holds: `hunk_sweep.rb` is there and run by hand,
`check_pinned_mutations.rb` is there and gates from ci.yml, and layer 3
is absent on all three of its parts -- no runner, no tracked
surviving-mutant count, no scheduled job. What decided against building
it in this release was not the cost estimate but the seed: a ratchet is
a number that may only move one way, `040`'s correction says to take it
from a measured run rather than a guess, and the run that would produce
it is the one `024.71` -- still open, at the same target -- is the
precondition for. A runner with no measured seed is a script nothing
invokes and a job that cannot gate, which is worse than the gap it
would be filling. Recorded so the next session does not re-derive the
census to reach the same place.

**Re-triaged in 0.2.17** (`024.276`). Nothing about gems: this is about how much of *this tree* no test would notice changing, and its Area is `scripts/check_pinned_mutations.rb` and `scripts/hunk_sweep.rb`. It adds no capability and repairs no claim the product makes, so it belongs on the patch line and not in a capability release.

0.2.17 paid part of it in passing and found the shape sharply: five decisions fixed in `core/spec/meta/measured_claims_spec.rb` could not be pinned at all, because the manifest mutates `core/lib/` and `scripts/` only and refuses a spec file. Machinery that lives in a spec is machinery nothing can mutate — which is the gap this entry is about, arriving from inside it.
### 0.2.18: the 0.2.17 sentence above overstates it, measured

That paragraph says five decisions in `core/spec/meta/measured_claims_spec.rb`
"could not be pinned at all". **They cannot be pinned by the manifest,
and they are pinned.** Four of them were inverted by hand in a scratch
copy, one at a time:

```
scope narrowed to one file      17 examples, 2 failures
published pages excluded        17 examples, 1 failure
thousands separator ignored     17 examples, 1 failure
citation pattern unused         17 examples, 5 failures
```

Every one is caught, by a second example in the same file — which is
precisely what `check_pinned_mutations.rb`'s own header prescribes for
a spec, and for a stated reason: the applier writes to the real file
and restores it, so mutating a spec could delete the example being run.
The manifest's silence there is a scope decision, not a hole.

This is the class this register calls "promoting a finding is making a
claim": the sentence was written in the release that found the shape,
read true, and was never run against the tree.

### Retargeted to 0.3.0, on this entry's own argument

Layer 3 is unbuilt and its blocker is unchanged: a ratchet is a number
that may only move one way, `040`'s correction says to seed it from a
measured run rather than a guess, and the run that produces the seed is
the one `024.71` is the precondition for. `024.71` was measured in this
release and moved to 0.3.0 — it needs a parallel runner that does not
exist, and copying a booted Rails application per worker is minutes of
setup to save minutes of run.

A layer-3 entry cannot land in a release its own precondition is not
in. Both travel to 0.3.0 together, with `024.45` and `024.38`, which
are the same measurement problem seen from the product's side.



**Not taken in 0.3.0, and 0.3.0 is evidence for it.** The missing
third layer is a whole-tree measure of what no test would notice
changing. This release added five behavioural changes and each was
pinned by hand into `pinned_mutations.yml`, which now stands at 137
-- the manifest is layer two working exactly as described, and the
absence of layer one's automation is why every one of those pins was
a manual step. Still infrastructure of its own size.

**Retargeted to 0.3.2 in 0.3.0's closing sweep.** A measure of this
tree's own coverage. 0.3.0 pinned five decisions by hand, which is
the absence this entry names.

## Not attempted in 0.3.2: layer 3 is a capability

Layer 3 is a scheduled mutation run plus a ratchet gate in CI: a new
script, a recorded count, and a job that fails when the count rises.
That is a capability, and `docs/PUBLISHING.md` puts a capability
outside a patch — so taking it here would either mis-number the release
or hold the release for it.

Nothing about it has decayed in the meantime, and one thing has
improved: `check_pinned_mutations.rb` now refuses a `from:` that
matches no line, so layer 2 can no longer report a mutation as caught
because it was never applied. That closes the way layer 2 could have
been silently empty while the ratchet was still missing, which is the
worse of the two gaps this entry names.

Moved to 0.4.0.


**Retargeted to 1.0.0.** 製品のランタイム挙動ではなくテスト基盤・計測パイプラインの品質課題であるため、1.0.0 の品質保証体制整備で扱う。
## 024.137 `WorkspaceIndex#search` holds the index lock for the whole walk

```yaml
status: open
kind: defect
user-visible: yes
target: 1.0.0
```

**Area:** `core/lib/ovallsp/workspace_index.rb` (`#search`, `#rank`)

`workspace/symbol` runs a `downcase.include?` over every key of
`@by_symbol`, under `@mutex`, on every keystroke in the symbol picker.
`#find` has `@by_simple_name` for exact lookups; substring search has no
equivalent and cannot use that one.

**What a user sees:** the "Go to Symbol in Workspace" picker slowing as
the workspace grows, and — because the scan holds `@mutex` — it is the
same lock indexing takes, so a large workspace's picker can stall the
indexing behind it rather than only itself.

**Direction:** not a second index by default. Measure first: this is
recorded with no measurement at all, and `CLAUDE.md` says a claim about
this tree's numbers is derived rather than typed. The cheap
countermeasure if it does matter is to snapshot the key set under the
lock and filter outside it, which removes the interference without
adding an index to keep consistent.

**Where this came from:** `008.5`'s `## 残課題`. See `024.139`.

### Half of this is fixed in 0.2.16, and the entry stays open for the other half

Everything above this line is the entry as it was written. It is kept
because two of its sentences turned out to be false and the correction is
the useful part of the record — and because the half it is right about is
still true after the fix.

**The last sentence of the first paragraph is wrong.** `@by_simple_name`
maps a *downcased simple name* to the SymbolIds sharing it — its keys are
exactly the strings this query is matched against. `#find_by_simple_name`
looks a key up exactly because exact lookup is that method's question;
nothing stopped a substring search from scanning the same keys. Scanning
them is what `#search` does now, and it is the third *query* to be moved
off a full scan of the symbol table — `#method_symbol_ids` in 0.1.14,
`#prefix_search` in 0.2.0, this in 0.2.16 — each found separately, each
having derived per symbol a value an index was already holding.

The first of those moved onto `@by_owner_kind`, not onto
`@by_simple_name`: it is asked once per ancestor, and 0.1.14 grew the
singleton chain from one entry to six, so one `Widget.` completion went
from one full scan to six. This paragraph said `@by_simple_name` for all
three until a review round checked it against that structure's own
comment, against `workspace_index_cost_spec.rb`'s pre-existing example,
and against the pre-0.1.15 body of the method.

Measured on 14,958 distinct SymbolIds (16,688 declaration entries, 8,259
distinct simple names, 1,039 files) from five installed Rails components.
**One run, four implementations, one process, one index**; median of 25
interleaved calls at `limit: 100`. The run's own control is that all four
agree on every answer, digested over name, kind, owner, uri, position and
key set — they did, for every query.

| query | before | after | no `:simple` carry | snapshot | snapshot's lock hold |
|---|---|---|---|---|---|
| `""` (picker opens) | 17.9ms | 17.5ms | 20.1ms | 21.1ms | 16.6ms |
| `"a"` | 13.6ms | 11.4ms | 12.9ms | 15.6ms | 10.9ms |
| `"as"` | 5.5ms | 2.1ms | 1.7ms | 6.3ms | 1.5ms |
| `"act"` | 4.9ms | 1.4ms | 1.1ms | 5.6ms | 0.9ms |
| `"record"` | 4.3ms | 1.1ms | 0.7ms | 4.8ms | 0.5ms |
| `"association"` | 4.1ms | 1.1ms | 0.8ms | 4.7ms | 0.2ms |
| `"save"` | 3.6ms | 0.8ms | 0.5ms | 4.2ms | 0.1ms |
| `"connection"` | 4.3ms | 1.2ms | 0.8ms | 4.8ms | 0.3ms |
| `"zzzznope"` | 3.6ms | 0.7ms | 0.4ms | 3.9ms | 0.0ms |

This is the only table. An earlier draft of this entry carried different
figures from the code comment beside it and from the report that
accompanied it — three framings of one measurement, disagreeing about
whether the picker's opening state improved or regressed, in a change set
whose whole argument turns on that row. `#search`, `#rank` and
`spec/meta/workspace_index_cost_spec.rb` now all cite these numbers.
There is no separate "lock held" column for the first two: their whole
method body is inside `@mutex`, so the call time *is* the hold.

**What is fixed.** Deciding which symbols match no longer derives a name
per symbol. A query of two characters or more falls from 3.6–5.5ms to
0.7–2.1ms — roughly four times — and that is per keystroke, which is
where the repeats are.

**What is not, and why this entry stays open.** The empty query is
17.9ms before and 17.5ms after: unchanged. It matches every symbol in the
workspace *by definition*, so no improvement to "which symbols match" can
reach it; what it costs is building and ranking 16,688 candidates. And
the empty query is not an edge case — **it is what the picker sends when
it opens**, so it is the first thing a user experiences, and the second
is a one-character query at 11.4ms. Both remain linear in workspace size.

The consequence in the second half of **What a user sees** also survives,
though its stated mechanism was wrong (below): an open picker still
delays indexing, because the delay comes from the *outer* lock and the
request still holds that for its whole duration. Shortening the request
by four times shortens the stall by four times for a typed query, and not
at all for the state the picker opens in.

So the paragraph in `KNOWN_LIMITATIONS` is **narrowed, not removed** — in
both languages. Retiring it would have published silence about behaviour
the product still has; `CLAUDE.md`'s "promoting a finding is making a
claim" applies in this direction too, because deleting a limitation
restates it in the present tense as absent.

The entry's proposed countermeasure was the wrong shape twice over:

- **The snapshot does not pay.** Copying `@by_symbol.keys` under the
  lock, filtering outside it and re-taking the lock for the survivors is
  slower end to end than the shipped code at every one of the nine
  queries, because the filter still derives a simple name per symbol and
  now allocates a key array and a second hash lookup per survivor. Nor
  does it reliably hold the lock for less: ranking sits inside its second
  critical section, so the picker's opening state holds the mutex for
  16.6ms of a 21.1ms call — against 17.5ms for a call that never releases
  it. It only wins on hold time while a query is being typed, which is
  the case that was already cheap. It also opens the window the entry's
  own author flagged, in which a copied key names a symbol removed while
  the filter ran.
- **The lock it names is not the one indexing waits on.** `Server`
  dispatches `workspace/symbol` inside `with_index_snapshot`, which is
  `@index_mutation_mutex.synchronize` — and every index mutation
  (`#apply_file_summary`, the cold-index commit, the changed-files batch)
  commits under that same outer lock. `server_spec.rb` has an example per
  read request pinning that deliberately, so indexing blocks for the
  whole request whatever the inner lock does. What shortens the stall is
  shortening the call; releasing the inner mutex mid-scan would have
  measured as exactly zero improvement.

The second is the more general point: an entry naming a lock as the cause
was reasoning from the method it was reading, and the binding lock was
one layer up in a different file. Note what that does *not* buy — the
mechanism was misattributed, but the consequence the user was told about
was correct, so correcting the mechanism is not grounds for deleting the
user-facing paragraph.

**A fixture that could not distinguish what its own title claimed.** The
first control written for case-insensitivity indexed `::User` and
`::UserProfile` and asserted `search("USER")` returned them in that
order. `::User` sorts ahead of `::UserProfile` on the *name* half of the
ranking key regardless, so the example answered the same whether `#rank`
compared the bucket key against the downcased needle or against the raw
query — the exact-match half of its title was pinning nothing. Run, not
reasoned: with `rank(matches, query.to_s, limit)` the whole file reported
82 examples, 0 failures. The fixture now puts the exact match *last* on
the tail key (`::Widget` in `z.rb`, `::AbstractWidget` in `a.rb`, query
`"WIDGET"`), so the two candidate implementations invert the pair, and
the mutation is registered in `spec/meta/pinned_mutations.yml` — which is
this repository's own countermeasure for exactly this class and which the
first version of this change set did not use.

**Two lines this change cannot pin behaviourally**, recorded rather than
faked:

- `#rank` reading the carried bucket key is a source-text decision, held
  in `spec/meta/workspace_index_cost_spec.rb` the way this class's other
  cost decisions are. The first version of that assertion named the bare
  `fetch` call, which the explanatory comment inside `#rank` contains
  verbatim — so the check was answered by the prose it sat next to, and
  subscripting the hash instead left everything green. The needle now
  carries syntax no sentence would.
- `#search`'s `@by_symbol.fetch(symbol_id, [])` cannot take its default
  through any public path: `#replace_file` writes both structures and
  `#remove_file_locked` prunes both in one critical section, and `#search`
  never leaves `@mutex`. Subscripting instead leaves the whole
  behavioural file green. It is not a decision taken here in any case —
  `#initialize`'s comment states the rule for the class and all six
  readers of `@by_symbol` follow it. A source-text check that they all
  still do would be the countermeasure if a seventh ever diverges; it is
  not written, because a review loop is for fixing what was found.

**And a measurement trap, for the third recorded time.** The first
before/after comparison put this repository's own `core/lib` in the
corpus. Editing `workspace_index.rb` moved declaration line numbers
*inside the corpus*, so five of eight answer digests differed and the
change looked as though it had altered the answers — while an in-process
comparison of the two implementations against one index said "identical"
at the same moment. `CLAUDE.md` records this exact corpus as one of its
three false results, which is what made the contradiction worth chasing
instead of picking whichever number was more convenient. The corpus above
is installed gems only, and the harness refuses a root inside this tree.

**Re-triaged in 0.2.17** (`024.276`). Workspace symbol search scans every symbol on every keystroke. *(That sentence was already false when it was written -- 0.2.16 replaced the full scan with an index on the names being matched, which the published limitation says and this line did not; driven in 0.3.2, see below.)* No capability, no gem question — a repair to something `W3` already claims works. Its body carries a warning worth heeding before re-measuring: a corpus run once looked as though the change had altered the answers while an in-process comparison of both implementations against one index said they were identical, and `CLAUDE.md` names that exact corpus among its three false results.

### 0.2.18: the empty query's cost, split — and why it stays where it is

The table above times the query end to end. Split, on 997 files of four
Rails components (8,241 simple names, 14,590 symbols), median of 15:

| query | matches | building the list | ranking | whole |
|---|---|---|---|---|
| `""` | 16,194 | 5.9ms | 6.5ms | 12.4ms |
| `"a"` | 10,612 | 4.2ms | 4.3ms | 8.5ms |
| `"save"` | 59 | 0.4ms | 0.0ms | 0.5ms |

Roughly half and half for the state that costs the most. Nobody had
split it before; the previous rounds timed the whole call, and the entry
above says in as many words what that hides.

**Two optimisations were considered against that split and neither is
taken.**

*A streaming top-N*, fusing the build and the rank so 16,194 hashes are
never allocated, is worth about 2x on one frame — and replaces a legible
`min_by(limit)` with a hand-rolled bounded heap. `048`'s result is that
eight of eight optimisations of working code failed measurement; this
one passes, narrowly, and buys a frame the user sees once per picker
opening.

*Early exit on the empty query* looked free and is not. The rank key's
primary discriminator is `symbol_id.name`, **not** the
`@by_simple_name` bucket key — so walking the buckets in sorted order
and stopping at `limit` would change *which* hundred symbols the picker
shows. That is a user-visible answer, not a speed-up.

**Retargeted to 0.3.0.** What remains is inherent to "match everything":
the empty query is every symbol in the workspace by definition, and the
Direction rules out a second index by default. The published limitation
already states the cost, with its measured numbers, in both languages.

`024.139` is the sibling that this one's `#find` sentence pointed at.


**Driven at 0.3.0, and the cost is smaller than the title suggests.**
2,000 classes indexed, 200 searches: **0.031s total, 0.16 ms each**.
The scan really is O(every symbol) -- that part of the entry is
structurally true -- but at a workspace of this size it is not
something a user meets. Recorded so the number is here before anyone
optimises on the strength of the heading; the case that would justify
it is a workspace an order of magnitude larger, and this project has
not measured one.

**Retargeted to 0.3.2 in 0.3.0's closing sweep.** Measured at 0.16 ms
per search over 2,000 classes -- cost, and small, so the patch line
and not urgently.

## Re-read and re-driven in 0.3.2: the entry describes code that is no longer there

It says `#search` "runs a `downcase.include?` over every key of
`@by_symbol`". It does not, and has not for some time — it walks
`@by_simple_name`, the same index `#find` uses, and only then reaches
into `@by_symbol` for the entries of the names that matched. The
premise the cost was argued from is gone.

Measured over this repository's own `core/lib` — 89 files, 1,874
symbols — with `limit: 100`:

    search("a")                    0.95 ms   (100 hits, the cap)
    search("build")                0.08 ms   (20 hits)
    search("reso")                 0.12 ms   (49 hits)
    search("definitely_not_present") 0.06 ms  (0 hits)

A single-character query is the worst case and costs under a
millisecond. What survives of the entry is the *lock*: the walk still
holds `@mutex`, which is the lock indexing takes, so a large enough
workspace could still put a picker keystroke in front of indexing. That
is a real shape and this measurement does not reach it — 1,874 symbols
is a small workspace, and the entry's concern was a large one.

So it stays open on the half that was not measured away, with the half
that was struck out rather than left to be quoted forward. Moved to
0.4.0: what is left needs a workspace big enough to show it, which is
an experiment to set up rather than a fix to write.


**Retargeted to 1.0.0.** シンボル検索の並行性最適化であり誤答を生じるものではないため、1.0.0 のマルチスレッド・スナップショット再設計で扱う。

**Retargeted to 0.4.1.** ROADMAP.md and Task 036 phase 0.4.1 for WorkspaceIndex#search lock granularity.

**Retargeted to 1.0.0.** 0.4.1 partial improvement: workspace/symbol bypasses the Server index_mutation_mutex, so it can proceed while a background pass holds that outer lock. WorkspaceIndex#search still holds its internal mutex for scanning and ranking, contends with index writers and runs on dispatch. Large-index search cost and inner-lock contention remain for 1.0.0; both language limitations now describe this boundary.
## 024.151 A check can be disabled, and no check notices — closed on one instalment in 0.3.2, reopened

```yaml
status: open
kind: defect
user-visible: no
user-visible-note: >
  Internal, and it is the largest single class this project has
  recorded: 55 confirmed instances from one review round. Nothing a
  user meets; everything this project uses to decide whether a change
  is sound.
target: 1.0.0
```

### 0.2.18: the two checks that had no reachability assertion at all

Surveyed rather than assumed. Of the seven `scripts/check_*.rb`, five
have a spec that asserts how much they read — `doc_links` and
`site_links` six ways, `home_paths` and `suites_ran` two,
`interpreter_sessions` its `sessions=` count, which this session added
for exactly this reason. **Two had none: `check_pinned_mutations` and
`check_swallowed_failures`.**

Both now do, and the two gaps are not the same size, which took driving
to find out:

- **`check_swallowed_failures` has no emptiness guard at all.** Its
  `Dir.glob` returning nothing leaves `problems` empty, and empty is
  what it reports as success. The spec now asserts it found at least 100
  rescue sites in `core/lib` — a floor, because the exact number changes
  every release and a scan that has stopped seeing the directory does
  not return 140-something.
- **`check_pinned_mutations` already refuses an empty manifest** — exit
  1, with a message. *The first draft of this note said it did not, and
  driving it said otherwise.* What nothing caught is a manifest cut to a
  handful: not empty, consistent with itself, and it passed both
  examples. The floor is 50.

**This does not close the class.** 55 instances were confirmed and these
are two; what it closes is the two checks whose own reachability nothing
defended, which is the shape at its most embarrassing — a checker that
guards other people's guarantees and not its own.

**Retargeted to 0.3.0.** The remaining instances are spread across the
tree and each needs its own assertion; the countermeasure is a habit
(every check asserts what it read) rather than a change, and
`pinned_mutations.yml` at 100 entries is that habit already working. It
is not a defect one release closes.

**Area:** `core/spec/meta/pinned_mutations.yml`,
`scripts/check_pinned_mutations.rb`

0.2.14's round 2 took twelve guarantees and tried to make each false
while every check stayed green. **It succeeded against all twelve.** The
individual breaks are recorded in
`docs/design/tasks/046-0.2.14-making-the-record-true.md`; the class is
one sentence:

> The checks are correct. Their **reachability** is not defended.

The sharpest instance, and the one that shows the shape: `SKIP` in
`check_doc_links.rb` was an ordinary constant. Widening it dropped
inspection from 537 files to 117, left a dangling citation in a
`core/lib` source comment unreported, and all four examples passed —
because the examples asserted *outcomes on fixtures*, and none asserted
*how much of the tree was read*. The file's headline claim, "source
comments are in scope, deliberately", was one edit away from false and
nothing in the tree could tell.

**This is `CLAUDE.md`'s oldest rule, applied one level up.** *Behaviour
that no test fails on when it is reverted counts as a defect* — the
checks are behaviour, and almost none of them was pinned.

### What was built in 0.2.14, and why it is not enough

- **Coverage floors.** A scanner reports what it read, per root, and a
  spec asserts each is non-zero. Structural, so not a number to
  maintain, and not a second copy of the exclusion. Applied to
  `check_doc_links`.
- **The mutation manifest reaches `scripts/`.** `042`'s D7 exists to ask
  *does this example fail when the decision it names is inverted*, and
  until now it could only ask that of `core/lib` — so no decision inside
  a check could be pinned by the one mechanism built for pinning
  decisions. Seven entries added: `SKIP`, the relative-link pass,
  `--others`, the pending test, the `NOT YET` exemption, the
  re-derivation refusal, the SBOM comparison.
- Not the specs. The applier writes to the real file and restores it,
  which is safe for a script a spec shells out to and is **not** safe
  for a spec file, where the mutation could remove the example being
  run. A decision inside a spec needs a second example instead.

**What remains open is most of it.** 55 confirmed findings, and the
honest statement is that they were fixed at the rate of one mechanism
per class, not one patch per finding. In particular:

- Several checks prove wiring by **substring search** — an error
  message, an exemption comment, or a script's own usage string
  satisfies them. `release_gate_spec` and `script_encoding_spec` are
  both this shape.
- `preflight.rb` is 178 lines of gate that no spec reads: the whole
  thing can be reduced to a no-op with every check green.
- Several scanners' scopes are hand-written glob or extension lists —
  the exact defect the citation scanner was fixed for, in the scanners
  that check the citation scanner.

**Direction.** Not 55 patches. Two mechanisms, in this order:

1. **Every check states its own coverage, and a spec asserts a floor on
   it.** `check_doc_links` is the worked example. This kills the whole
   "narrow the input" family at once.
2. **Wiring is proved by execution, not by text.** A check that claims
   something is invoked should invoke it, or read a manifest that does,
   rather than grepping for its name. Every substring-based instance
   collapses into this one.

*Recorded rather than done, deliberately. `CLAUDE.md` bounds a review
loop at three rounds finding defects and then says to ship with what is
open written down — a 55-finding sweep started at round 2 is exactly the
unbounded loop that rule exists to prevent, and the countermeasures
above are worth more than the patches would be.*

### The ten instances round 2 and round 3 confirmed, listed

Recorded here rather than as ten entries: each is this class in a
different check, and the register's rule is one entry per defect. The
Direction below is what closes all ten; a patch that fixes one of them
and not the shape has not closed anything.

- **An Area line C3 cannot parse counts as naming no paths, so the path-existence guarantee is opt-out, and it never looks at a resolved entry at all**  
  ``scripts/deferred_findings.rb` (`AREA_PATH`, `#area_paths`), `core/spec/meta/deferred_findings_spec.rb` ("names only paths that exist, in every open entry's Area"), `docs/design/tasks/024-deferred-review-findings.md` (024.25's Area line)` — 046's RC-3 is "pointers with no resolver", and C3 answers it for `**Area:**` lines. `AREA_PATH` matches only a backticked path rooted at `core|vscode|scripts|docs|site|.github`, and `area_paths` returns `[]` for anything else with no signal at all, so an entry the matcher cannot read is silently treated as making no claim rather than as an entry the check could not verify. Two of the 57 open defects are already outsi

- **check_doc_links' unreadable-file and shallow-clone refusals are unpinned — append to 024.151 rather than opening separately**  
  ``scripts/check_doc_links.rb` (lines 128-129 and 295-301), `core/spec/meta/pinned_mutations.yml`, `core/spec/meta/doc_links_spec.rb`` — The `unless unreadable.empty? … exit 1` block is 0.2.14's repair for a swallowed failure — its own comment says "until 0.2.14 this comment claimed and nothing did" and cites CLAUDE.md's rule — and it shipped with no test. Deleting the seven lines leaves the spec green while a tracked file that is not valid UTF-8 is dropped from `inspected` with no output at all, so a citation of a document that has never existed pass

- **The SYNTHETIC allowlist can be widened to switch the detector off, and three documents cite it as the model of a guarded edit**  
  `scripts/check_home_paths.rb, core/spec/meta/home_path_guard_spec.rb, core/spec/meta/measured_claims_spec.rb, core/spec/meta/no_wall_clock_thresholds_spec.rb, CLAUDE.md` — Adding one word to SYNTHETIC turns the detector off completely, and every check stays green: the list's contents are pinned nowhere, `pinned_mutations.yml` has no entry for this file, and the only names an addition cannot be are the four the examples plant (alice, tkato, bob, carol). The mechanism is 024.151's class — widening an allowlist constant is its sharpest recorded instance — but the second half is its own de

- **release_gate_spec proves wiring by substring, so a mention, an error message or an echo counts as an invocation**  
  `core/spec/meta/release_gate_spec.rb (`haystack_excluding`, the `include?(base)` test at line 117)` — The check's stated guarantee is that an executable cited in RELEASE_CHECKLIST's evidence column 'is invoked by something that runs'. It is implemented as: does this basename appear on a non-comment line anywhere under core/spec, scripts/, or the five named callers. Nothing distinguishes a call from a mention. Round 1's fix — excluding the candidate's own file — closed only the self-naming case; the same string in a d

- **A row can be exempted invisibly and without limit, and the example guarding against the check going inert measures the unfiltered table**  
  `core/spec/meta/release_gate_spec.rb (the `[unwired marker]` skip at line 107, the cell join at line 65, the floors at lines 135-136), docs/RELEASE_CHECKLIST.md` — Any row containing `[unwired marker]` is skipped. The marker renders as nothing, nothing bounds how many rows may carry it, and nothing enforces the prose requirement that an unwired row 'must still say what does enforce the item now'. Because line 65 joins the 状態 column with the evidence column, the marker also works from the status cell. The example written to stop the check going inert — 'finds evidence to check i

- **release.sh's payload-hash, semantic-smoke and SBOM refusals are refusals only because of `set -euo pipefail`, and nothing pins that line**  
  ``vscode/scripts/release.sh` (lines 23, 195-206), `core/spec/meta/release_script_guard_spec.rb`` — Three of the script's named guarantees — the packaged payload-hash check (line 196), the semantic smoke (line 199) and the SBOM-vs-artifact check (line 206) — are bare commands with no `||`, no `if` and no status test. That they refuse rather than log is entirely a property of `set -euo pipefail` on line 23, and nothing in the repository asserts that line exists: `release_script_guard_spec.rb` asserts only that the t

- **No workflow guard pins that a gating CI step actually gates, so any of them can be switched off with every check green**  
  `.github/workflows/ci.yml, core/spec/meta/ci_skip_guard_spec.rb, core/spec/meta/site_version_guard_spec.rb` — Every spec that guards a CI-only check locates its step in parsed YAML and then asserts the step's `run` text. None of them reads the two parsed-YAML keys GitHub Actions actually uses to decide whether a step runs and whether its failure fails the job -- `if` and `continue-on-error` -- and none rejects a `run` line whose exit status has been neutralised with `|| true`, `; true` or `set +e`, because the assertion is `

- **The locale guarantee is proved by reading the scripts' text over a hand-written glob, and no script is ever executed under a bare locale**  
  `core/spec/meta/script_encoding_spec.rb` — This is 024.151's own named instance ("`release_gate_spec` and `script_encoding_spec` are both this shape") given an exact reproduction and a one-line direction; record it under 024.151 if the maintainer prefers. The guarantee — every script in `scripts/` survives `LC_ALL=C` — is enforced entirely by reading source text, and every part of that reading is narrower than the claim. (a) Line 47 tests `File.read(...).incl

- **The enumeration guard asserts no coverage, so narrowing its pathspecs to nothing leaves it green**  
  `core/spec/meta/untracked_visibility_spec.rb` — Another instance of 024.151's class, in the file 024.147's countermeasure lives in. The third example builds `offenders` from `RepoFiles.list(UNTRACKED_ROOT, "scripts/*.rb", "core/spec/meta/*.rb")` and asserts it is empty. Nothing asserts the enumeration produced any files, and nothing asserts the needle logic would flag a planted offender, so an input of zero files is indistinguishable from a clean tree. The tree al

- **design_doc_drift_spec's non-empty floor covers three of the six extractions the file reads, so §5 can pass comparing two empty lists**  
  ``core/spec/meta/design_doc_drift_spec.rb` (the `extracts a non-empty list from each place it reads` example)` — The example exists because "[e]ach example above compares two lists, and would pass on two empty ones", and its name says it checks "each place it reads". It asserts three floors — §6's documented block, `contributes.commands`, `contributes.configuration.properties` — out of six extractions in the file. Nothing floors §5's documented block, nothing floors the status strings scanned out of clientPresentation.ts, and n

**Re-triaged in 0.2.17** (`024.276`). Nothing about gems: the subject is whether this repository's own checks are *reachable*, and twelve of them were made false with every check green. It adds no capability, so it belongs on the patch line.

0.2.17 paid several instalments of it — coverage floors on the measured-claim scanner and the home-path scanner, a reader for `released-in:` which had none, and a check that open entries do not repeat a justification word for word. Each is the shape this entry's Direction asks for: an answer where the value is produced, rather than an assertion at each reader.


**Not taken in 0.3.0.** Defending the checks' reachability is a
change to every checker, and this release instead spent its
measurement on the entries the release owed. Worth noting from the
sweep: two of 0.3.0's own checks *did* catch a disabled guard --
`check_pinned_mutations` refused a `from:` that matched zero lines
twice, and once that matched five -- so the class this entry names
is real and the instances it names are not all still open.

**Retargeted to 0.3.2 in 0.3.0's closing sweep.** The checks'
reachability is this repository's own machinery, which the table puts
on the patch line.

**An instalment paid in 0.3.2.** The last one named in the entry: `design_doc_drift_spec`'s "extracts a non-empty list from each place it reads" floored three of six extractions. \S3's activation JSON, \S5's status-bar block and the strings scanned out of `clientPresentation.ts` had nothing under them, so any of the three could have returned nothing and compared `[] == []`. All six are floored now. The class the entry names is not closed -- it never can be by one edit -- but its own Direction is spent, and what remains of the reachability question belongs to whichever check acquires the next gap.

## Reopened in 0.3.3: the entry was closed on one instalment of ten

The paragraph above ends by saying the class is not closed, and the yaml
over it said `status: fixed` / `released-in: 0.3.2`. Both cannot be true,
and the yaml is the half every check reads — this file's legend says so
in as many words. The heading has been amended and the entry is open
again at 0.4.0.

The 0.3.2 work is not in doubt: the six floors are in
`core/spec/meta/design_doc_drift_spec.rb` and
`056-0.3.2-the-backlog-the-0.3-line-owes.md` records exactly that
instalment. What is wrong is the scope of the closure. It is **one** of
the ten instances enumerated under "The ten instances round 2 and round
3 confirmed, listed", against the 55 confirmed findings this entry's own
note states, and closing on it handed the remainder to "whichever check
acquires the next gap" — which is nothing, because no successor entry
was opened. That is the shape this register's own header forbids and
records `024.90` for.

**Two of the ten are verifiably unchanged**, checked here rather than
inferred:

- `core/spec/meta/release_gate_spec.rb` still proves that a cited script
  is invoked by asking whether its basename appears as a substring
  somewhere under the roots it searches, and its `wired?` answers `true`
  unconditionally for the `ts_test` and `ci_job` kinds. Direction
  mechanism 2 — "Wiring is proved by execution, not by text" — is
  unimplemented, not spent.
- `vscode/scripts/release.sh`'s `set -euo pipefail` is what makes three
  of that script's named refusals refuse rather than log, and nothing
  asserts the line: `core/spec/meta/release_script_guard_spec.rb` does
  not mention it, `core/spec/meta/pinned_mutations.yml` has no entry for
  the file, and a repository-wide search for `pipefail` in tracked `.rb`
  and `.yml` files reaches only `.github/workflows/ci.yml`, which is
  about something else. The entry's body cites line 23 for it; the line
  has since moved, which is the second reason to read the file rather
  than the citation.

Two others are repaired and are not counted as open:
`core/spec/meta/untracked_visibility_spec.rb` now floors its enumeration,
and `core/spec/meta/ci_skip_guard_spec.rb` now reads the two parsed-YAML
keys that decide whether a step runs.

**Reopened rather than replaced by a successor.** The class is what the
number means, and the tree cites it that way — source and spec comments
in both `core/spec/meta` and `scripts` name `024.151` as "the class". A
successor would have to inherit those citations to be worth anything,
which is this entry under a new number. `released-in:` is dropped
because the legend puts it on a resolved entry only; the 0.3.2
instalment is recorded in the paragraph above.

The Direction stands unchanged and is what closes this: not 55 patches,
two mechanisms, and 0.3.2 spent an instalment on the first of them.


**Retargeted to 1.0.0.** 検査無効化時のミューテーション検知自動化（Layer 3）は、1.0.0 の品質保証・カバレッジ基盤整備で扱う。
## 024.290 Nothing is reported about a call whose receiver is `Object`

```yaml
status: open
kind: friction
user-visible: yes
target: 1.0.0
```

**Area:** `core/lib/ovallsp/diagnostics/engine.rb` (`closed_nominal?`)

The cost of `024.230`'s decline, and the entry that carries it now that
`024.230` is closed.

**`Object`'s member set is whatever the process has loaded.** Every gem,
every core extension and RubyGems itself adds to it at run time, and the
bundled signatures declare a fraction. So the undefined-method check
never judges an `Object` receiver closed — which includes every bare
call written at the top level of a file.

What that costs is a genuine typo written there, which is silent.

**Measured in the other direction**, which is why the decline exists: over
997 files of activesupport, activerecord, actionpack and railties,
judging `Object` enumerable produced **25 reports and removed none** —
nine `gem`, four top-level `include`, seven JRuby-only names — every one
false. `024.239` met the same fact from the other side and had to
hard-code three names Ruby gives every object that RBS omits; a list
like that can only ever be partial.

**Friction rather than a defect**, on section 0's distinction: this is
the engine declining, not asserting.

**It resolves the way `024.129` does** — by knowing what is actually on
`Object` in this project, which is `024.R7`'s question. Until then there
is nothing to narrow here that would not be the 25 reports again.

Asserted rather than described: `object_receiver_decline_spec.rb`'s
"also says nothing about a genuine typo at the top level, which is what
it costs".


**`024.R7` shipped in 0.3.0 and does not answer this entry's question.**
That is worth stating plainly, because this entry and `024.129` and
`024.289` all say they resolve once the engine knows what is really on
the receiver, and name `024.R7` as where that knowledge comes from.

Measured against the release's own Rails fixture, agent booted, index
built:

    gem-index size: 2078
      Object   instanceMethods=0
      Kernel   instanceMethods=0
      String   instanceMethods=0
      Array    instanceMethods=0
      Integer  instanceMethods=0

The reason is in `RuntimeAgent::Agent#gem_index_result`, which walks
every named module and then `gem_for(mod, name) or next`: a module is
reported only when `Object.const_source_location` puts it under
`…/gems/<name>-<version>/`. A core class is not there, so it is skipped
before anything is asked of it. The index is 2,078 gem classes and no
core ones.

So the direction these three share needs the Agent to report the core
classes as well -- a scope change to `024.R7`'s walk, not a change to
the check that reads it. Whether that is affordable is its own
question: `Object`'s own list is large, it is what `024.230`'s 25 false
reports and 0.3.0's own 151 were both about, and the walk currently
earns its cheapness from that filter.

**Retargeted to 0.4.0 in 0.3.0's closing sweep.** An `Object`
receiver becoming judgeable is the largest of the enumeration
answers, and `024.R7` as shipped does not carry it.

**Retargeted to 1.0.0.** トップレベル定義や動的メソッドとの衝突を避けるための意図的沈黙であり、1.0.0 の型階層トップレベル再設計で扱う。
## 024.318 A workspace directory shaped like a gem path would be attributed to a gem

```yaml
status: open
kind: defect
user-visible: no
user-visible-note: >-
  The misattribution is driven; its consequence is not. Confirming
  that a monorepo's own class is then treated as closed needs a
  monorepo workspace with a booted Agent, which is why this is filed
  at the shape rather than at the report it would produce.
target: 1.0.0
```

**Area:** `core/lib/ovallsp/runtime_agent/agent.rb`, `GEM_PATH`

`%r{/gems/(?<gem>[^/]+-[0-9][^/]*)/}` matches anywhere in the path
`const_source_location` returns. A repository keeping local engines
under `gems/billing-1.0/` would have its own classes filed under a
"gem", and a gem-index entry makes a receiver closed — so the check
would report the workspace's own methods as missing.


**Retargeted to 1.0.0.** gem 形状のワークスペースディレクトリ誤判定防止は、1.0.0 のライブラリ境界判定再設計で扱う。
## 024.320 No check knows which lock guards what

```yaml
status: open
kind: friction
user-visible: no
user-visible-note: >-
  Internal. It is filed because the thing it would guard -- which
  mutex covers which state, and in what order they may be taken -- is
  stated in one document and enforced by nobody, and a wrong answer
  there is a data race rather than a stale sentence.
target: 1.0.0
```

**Area:** `docs/design/docs/02-architecture.md`'s threading section,
every `Mutex.new` in `core/lib`

The last of the three rows in `docs/DOCUMENTATION_MAP.md` that could
be mechanised and is not. `024.317` closed three of six; the other two
ask for a judgement no scanner can make -- whether a revert left
documentation behind, whether a review round found the same place the
previous one did -- and this one does not.

The shape is `rescue_verdicts.yml`'s, which works: enumerate the
sites, require each to be accounted for, fail on one that is not.
Every `Mutex.new` in `core/lib` would carry an entry naming what it
guards and where it sits in the lock order, and a new one without an
entry would fail. `0.3.2` found the value of that from the other
direction: `#incoming_calls_result` reads `@file_summaries` without
`@index_mutation_mutex`, which `#apply_file_summary` writes under, and
nothing in the tree says so — it took reading both to find out, and
the answer is now a comment that the next reader may or may not see.

Not in 0.3.2 because the enumeration is the work, not the check: each
mutex needs its guarded state written down and argued, which is what
`024.122` cost for the rescues.

---



**Retargeted to 1.0.0.** アーキテクチャの並行性検証・内部品質課題であり、1.0.0 のスレッドモデル再構築（Task 037）で扱う。
## 024.321 A stdlib class can be answered about but not judged against — the half 0.4.0 left

```yaml
status: open
kind: defect
user-visible: yes
target: 1.0.0
```

**Area:** core/lib/ovallsp/signatures/environment.rb

- found by: core/lib/ovallsp/signatures/environment.rb:119 and :305
- RBS::EnvironmentLoader.new is used with no add(library:), which loads Ruby's core signatures and no stdlib library. Driven: env.load(workspace_root: nil) then declares? is true for String/Integer/Array/Hash/Set/Time/File and false for JSON/Date/URI/Logger/CSV/Digest, with 0 ancestors for each. Costs answers rather than correctness -- a fixture requiring json and date produced no diagnostics at all in :safe mode, so the engine declines rather than reporting wrongly. What a user loses is hover, completion and go-to-definition on the stdlib beyond core.

**Direction:** Add the stdlib libraries RBS ships to the loader, and decide the set deliberately rather than by listing what came to mind: RBS::Repository knows what is available, and loading everything costs startup time this project measures. The control that matters is that no *new* report appears -- the gap costs answers, not correctness, so the fix must not turn a silence into a wrong answer. Drive it with a corpus run before and after, with unknown-method as the control.

---



## Half of this shipped in 0.4.0, and the half that did not is a decision

**Fixed:** the loader adds every stdlib library RBS ships — 61 of them,
listed through `RBS::Repository#gems.keys` rather than a directory guess.
`JSON`, `Date`, `URI`, `Logger`, `CSV` and `Digest` are names the engine
knows, so hover, completion and go-to-definition answer about them.
Measured on activesupport + i18n, 335 files: `unresolved-constant`
916 → 741, `unknown-method` 19 → 11, **0 introduced across every
category**, corpus-sha256 identical on both sides.

**Open, and this is what the entry is now about:** the diagnostics do not
use those signatures. A library signature is good enough to answer *from*
and not good enough to judge *against*, and that is measured rather than
cautious. Three silences became wrong reports the moment `declares?`
alone decided, each driven:

    include Singleton   `.instance` reported as a typo. RBS writes it
                        `def self.instance` on the module and cannot
                        express the `included` hook.
    include Open3       `popen2e` reported. Ruby 3.4.10 has it; RBS
                        4.0.3 omits it, with `pipeline*`.
    Shellwords.escape   a `Pathname` argument reported wrong.
                        `shellwords.rbs` says `(String str)`; the
                        implementation calls `to_s`.

And the libraries reopen core classes, which is a second shape: `json`
puts `to_json` on `Object`, `pp` puts `pretty_inspect` there,
`shellwords` puts `shellescape` on `String`, `bigdecimal` puts `to_d`
there from its own gem `sig/`. Ruby has none of them unless the program
required the library. Offered, they complete a label that raises when
picked; asserted, they silenced three correct `unknown-method` reports on
a plain fixture. So a member declared only outside core and the project's
own `sig/` is dropped from a type core declares.

**What is left is to make a library's signature judgeable when the
project actually loads it.** The parser already sees every `require`, and
the Runtime Agent already reports what the running application defines —
either could say which libraries are real for this project, which is the
fact both rules are standing in for. That is an experiment to design, not
a hunk, so it moves rather than closing.


**Retargeted to 1.0.0.** stdlib クラスに対する判定対象昇格は、1.0.0 の標準ライブラリ型推論・検証基盤で扱う。
## 024.R1 Rails-specific behaviour has no explicit boundary (roadmap, 1.0.0)

```yaml
status: open
kind: roadmap
target: 1.0.0
```

**Area:** `core/lib/ovallsp/server.rb`, `core/lib/ovallsp/parser_service.rb`,
`core/lib/ovallsp/local_inferencer.rb`

Rails detection gates exactly one thing: whether `RailsBootstrap.start`
spawns the Runtime Agent (`bin/rails` + `config/environment.rb` must both
exist). Everything downstream is not branched on "is this Rails" at all —
the same code runs either way, and in a plain Ruby project the
Rails-derived registries are simply empty, so those features contribute
nothing.

That part is a good property: a wrong Rails guess degrades to static
analysis instead of breaking, and it is the same path an untrusted
workspace takes when the Agent deliberately does not start.

The gap is that several Rails *conventions* are applied on filename and
method-name shape alone, with no Rails gate anywhere:

- controller-to-view ivar propagation matches
  `app/views/<dir>/<action>.*.erb`
- file-change classification matches `app/models/*.rb`, `db/schema.rb`,
  `db/structure.sql`, `db/migrate/`
- `before_action` is recognised by method name
- `enum`/`scope`/`delegate` generated-method facts are recorded by method
  name

So a plain Ruby project that happens to use those names or that directory
layout gets Rails semantics applied to it. No incorrect behaviour has
been observed — the registries those paths feed are empty without an
Agent — but the boundary is implicit, and nothing tests what a non-Rails
project experiences.

**Direction:** give the Rails conventions one explicit boundary (a
capability/profile decided once at initialize, from the same detection
that gates the Agent) rather than re-deriving "this looks like Rails"
from a path pattern at each site. Add a plain-Ruby workspace to the E2E
capability suite so the non-Rails experience is specified and verified
rather than assumed.

Deferred out of 0.1.6 deliberately: it is an architectural change across
three files, and 0.1.6's goal is that the capabilities already claimed to
work actually do.

One of the two things 1.0.0 requires (`docs/PUBLISHING.md`, "0.x, and
what 1.0.0 requires"): a plain Ruby project must be guaranteed, not only
a Rails one. Until then README's capability matrix carries ⚠️ for that
column and this entry is why.


## 024.R3 Feature parity roadmap, measured against Pylance

```yaml
status: open
kind: roadmap
target: 1.0.0
```

roadmap. Its three 0.2.0 rows are done; the table below carries a **shipped in** column so the entry can be read as a record rather than only as a plan. All three shipped outright. This sentence said whole-project diagnostics shipped *without* a capability row because its E2E example did not pass -- true of 0.2.0, retracted in 0.2.1 when `024.14` closed as "it does not reproduce, and did not need fixing". Row `G17` reads PASS with an example, and README marks the row ✅, not ⚠️. `024.14`'s correction reached five documents and not this one; caught in 0.4.0's opening.

Pylance is the closest well-known reference point for "what a language
server is expected to do" in a dynamically typed language with optional
type declarations, so it is a useful yardstick — not a target to copy.
Rows Pylance has that make no sense here (Jupyter support, IntelliCode's
ranked completions, Python-specific stub packaging) are deliberately
absent rather than listed and dismissed.

Capabilities were read from the `initialize` response and the code, not
assumed. As of 0.2.0: `hoverProvider`, `documentSymbolProvider`,
`definitionProvider`, `referencesProvider`, `renameProvider`,
`workspaceSymbolProvider`, `completionProvider`, `signatureHelpProvider`
and `semanticTokensProvider`. Everything below without a "shipped in" is
still absent.

| Pylance capability | OvalLSP before it | Planned for | Shipped in | Notes |
|---|---|---|---|---|
| Diagnostics across the whole project | Open files only | **0.2.0** | 0.2.0 (`G17`) | The first thing a user noticed as missing. `publishDiagnostics` fires from `reindex`, which only runs for open buffers, so a mistake in a file you are not looking at is invisible. Needs a workspace-wide pass plus a budget, or LSP pull diagnostics. |
| Docstrings in hover and completion | Type, origin and definition location only | **0.2.0** | 0.2.0 | Ruby has RDoc/YARD comments directly above a `def`. Nothing reads them. Hover shows what a thing *is* but never what it is *for*, which is most of hover's value. |
| Semantic highlighting (semantic tokens) | None | **0.2.0** | 0.2.0 | Unusually valuable in Ruby, where `foo` alone is ambiguous between a local variable and a method call on self — the engine already knows which, and the editor currently does not. Covers ERB templates' Ruby regions too, which the shared extraction path now makes free. Distinct from shipping a TextMate grammar, which is a non-goal: VS Code already associates `.erb`, and another grammar would only collide. |
| Inlay hints (inferred types, parameter names) | None | **0.3.0** | 0.3.0 | The type engine's answers are only visible on hover today. Inlay hints put them where the code is, which is the difference between a feature people use and one they remember exists. |
| Code actions / quick fixes | None | **0.3.0** | 0.3.0 | Each existing diagnostic implies one: define the missing method, correct the route helper name, fix the argument count. A diagnostic that only complains is half a feature. |
| Go to type definition | Go to definition only | **0.3.0** | 0.3.0 | Cheap given `explainType` already resolves the type: jump from an expression to the class it evaluates to, rather than to the method being called. |
| Document highlight (occurrences in file) | None | **0.3.0** | 0.3.0 | Small and self-contained: the reference index already answers this workspace-wide, so scoping it to one file is nearly free. |
| Call hierarchy | Find references only | **0.3.0** | 0.3.0 | An incremental step on the same index. Callers/callees of a method, navigable, rather than a flat list. |
| Auto-import / add `require` | None | **0.4.0** | — | Much weaker payoff than in Python: Rails autoloads, and plain Ruby projects mostly `require` at the entry point. Worth revisiting only after the plain-Ruby story (024.R1) exists. |
| Type checking strictness levels | One fixed set of checks | **0.4.0** (as per-check severity) | — | Pylance's basic/strict switch matters because its checks are numerous and opinionated. With the checks this engine has, a per-check severity setting would cover the same need more simply. |
| Signature help with active parameter tracking | Signature label only | **0.4.0** | — | Already useful; highlighting which argument the cursor is in is a refinement, not a gap. |
| Generating type stubs from source | RBS/RBI are read, never written | not planned | — | Interesting for library authors, irrelevant to the Rails application developer this Preview targets. |

Not planned, and listed only so their absence is a decision rather than
an oversight: unreachable-code dimming (RuboCop covers the same ground
for Ruby users), refactoring extractions beyond rename, and anything
notebook-shaped.

Ordered by what a user notices soonest rather than by effort:
whole-project diagnostics, then documentation in hover/completion, then
semantic tokens, then inlay hints and code actions. The first two are
noticed in the first ten minutes.

These versions are also carried in README.md and README.ja.md's
capability matrix, which is the user-facing statement of them; this
section is the reasoning behind each. Keep the two in step.


**Retargeted to 1.0.0.** A parity roadmap does not get fixed in a release; it terminates at the version whose definition it serves. The other two roadmap entries that are still open, 024.R1 and 024.R4, are both 1.0.0, and docs/PUBLISHING.md's 0.x section is what defines that bar. Unscheduled was the value that let it sit outside every release's reckoning.

### 0.3.3: the five 0.3.0 rows are filled in, three releases late

Inlay hints, code actions, go to type definition, document highlight and
call hierarchy each carried an empty **Shipped in** cell until here, and
the preamble above makes an empty cell an assertion — "Everything below
without a 'shipped in' is still absent." All five shipped in 0.3.0:
`vscode/CHANGELOG.md`'s 0.3.0 section names each, and
`core/lib/ovallsp/server.rb` advertises `inlayHintProvider`,
`codeActionProvider`, `typeDefinitionProvider`, `documentHighlightProvider`
and `callHierarchyProvider` in the `initialize` response, which is the
source this table says its capability list was read from. So this entry
asserted the absence of five capabilities across three shipped releases,
and broke its own "Keep the two in step" instruction, since `README.md`
and `README.ja.md` mark all five shipped.

Nothing about the roadmap changes: the rows are a record, the entry stays
open at 1.0.0 as a parity plan, and only the record was wrong.

## 024.R4 Only one platform is published or verified (roadmap, 1.0.0)

```yaml
status: open
kind: roadmap
target: 1.0.0
```

**Area:** `vscode/package.json` (`--target darwin-arm64`),
`.github/workflows/apple-silicon-release.yml`, `vscode/scripts/copy-core.js`

One VSIX is published, for `darwin-arm64`, and it is the only environment
any capability has been verified in. On every other platform the
situation is not "probably fine" but "unpublished": VS Code filters
Marketplace results by target, so there is nothing to install on Windows,
Linux, or an Intel Mac.

The obstacle is the vendored payload rather than the code. `prism` and
`rbs` ship as native extensions built for the packaging machine's Ruby
ABI, OS and CPU, so a VSIX is only valid for the combination
`PLATFORM_MANIFEST.json` records. Sideloading the darwin-arm64 build
elsewhere does not crash — `Ovallsp::VendorCompatibility` and
`platformCompatibility.ts` refuse the payload and explain why (ADR-0005)
— but it then depends on the user's own Ruby having prism/rbs, which is
unverified.

`.github/workflows/apple-silicon-release.yml` deliberately asserts an
arm64 interpreter before building, so it cannot be pointed at another
target as-is.

**Direction:** a per-target build matrix producing one VSIX per platform,
each built on that platform (never cross-compiled or emulated, for the
reason above), each running the capability suite against its own bundled
Core, and each published. `docs/SUPPORT_MATRIX.md`'s tiers then become
statements about verified artifacts rather than about one artifact and
several unknowns.

The other of the two things 1.0.0 requires (`docs/PUBLISHING.md`, "0.x,
and what 1.0.0 requires").

---

## 024.R10 The repository is closed to external contributions until 1.0.0 (roadmap, 1.0.0)

```yaml
status: open
kind: roadmap
target: 1.0.0
```

**Area:** `README.md`'s opening note, `docs/PUBLISHING.md`'s "External
contributions: none until 1.0.0", and the repository root, where a
contributing guide, a code of conduct and a support page stood until 058
with the Japanese translations of the internal process documents beside
them.

The repository does not accept issues or pull requests while the
developer is investigating and fixing things faster than an external
change could be reviewed against, and GitHub Issues are disabled. 058
removed the documents written for a contributor who cannot yet arrive —
`CONTRIBUTING`, `CODE_OF_CONDUCT` and `SUPPORT`, in both languages —
rather than keep them current for nobody, and with them the Japanese
copies of `DOCUMENTATION_MAP`, `PUBLISHING` and `CLIENT_BEHAVIOUR`, which
are internal process documents and are now single-language, as
`RELEASE_CHECKLIST` and `RELEASE_ARTIFACTS` already were. The
`/Applications` disclosure that lived in the contributing guide moved to
`SECURITY.md`, which stays bilingual because a user reads it.

**Direction:** at 1.0.0 — the point where the product is stable enough
for a contributor to work against (`docs/PUBLISHING.md`, "External
contributions: none until 1.0.0") — restore the three documents, decide
again which internal documents earn a translation, and re-enable Issues.
`README.md` states the closure and points here until then.

---


