# OvalLSP — Ruby Semantic LSP

[日本語版 README](README.ja.md) ·
[Official site](https://teruzvxght.github.io/OvalLSP/)

> **This project is under active development.** The developer is
> currently investigating and fixing things in this codebase, so
> **external issue proposals and pull requests are not currently being
> accepted** — reviewing them would be deprioritized against that
> ongoing work, risking overlap with changes already in progress.
> Reopening to external contributions is a 1.0.0 item (register entry
> 024.R10).

A monorepo for a semantic Ruby/Rails language server. Design background
and overall direction are documented in
[`docs/design/README.md`](docs/design/README.md) (Japanese, internal
design docs).

## Layout

- `core/` — the Ruby Core Language Server (`ovallsp`), implementing LSP
  3.17 over stdio/Content-Length framing.
- `vscode/` — the VS Code extension (TypeScript), a thin LSP client that
  launches `core/bin/ovallsp --stdio` per workspace folder.
- `docs/design/` — design documents (PRD, architecture, ADRs,
  implementation task notes; Japanese only, an internal engineering log
  from implementation).
- `docs/design/docs/12-release-and-support.md` — user-facing release
  documentation (Installation, Security model, Configuration,
  Troubleshooting; Japanese).
- `docs/SUPPORT_MATRIX.md` / `docs/RELEASE_CHECKLIST.md` — supported
  environments and the 1.0 release checklist (the latter is Japanese
  only).

## Capability matrix

Two axes: what the feature is, and which environment it runs in.

| | Meaning |
|---|---|
| ✅ | Verified end to end in that environment, by a test that fails if it breaks |
| ⚠️ | May well work — much of the engine is environment-independent — but nothing verifies it, so nothing is promised |
| version | Not built yet; the release it is planned for. A version alongside ⚠️ means it is planned for that release but will still be unverified in that environment |

Everything below assumes the published artifact, which is **darwin-arm64
only**. No VSIX is published for Windows, Linux, or Intel macOS; doing so,
verified per platform, is what 1.0.0 requires (024.R4).

| Feature | Rails, trusted workspace | Rails, untrusted workspace | Plain Ruby (no Rails) |
|---|---|---|---|
| Core starts, reaches a ready state | ✅ | ⚠️ | ⚠️ 1.0.0 |
| No process survives closing the window | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Hover: literals, constructors, locals | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Hover: Active Record finders | ✅ | ⚠️ | — |
| Hover: `@ivar` in a view, from its action | ✅ | ⚠️ | — |
| Completion: stdlib methods (RBS) | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Completion: workspace class instance methods | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Completion: workspace class singleton methods | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Completion after `self.` | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Completion: model columns and associations | ✅ | ✅ | — |
| Completion: Active Record instance API | ✅ | ⚠️ | — |
| Completion: Active Record class API | ✅ | ⚠️ | — |
| Completion: route helpers | ✅ | — (no Runtime Agent) | — |
| Completion at the start of an identifier — workspace classes, locals in scope, methods callable here | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Completion inserts a call template with tab stops | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Hover on a method shows its parameters | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Go to definition: workspace methods | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Go to definition: model columns/associations | ✅ | ⚠️ | — |
| Go to definition: stdlib (into RBS) | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Diagnostics: syntax errors | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Diagnostics: unknown method on a workspace class | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Diagnostics: unknown method on a model | ✅ | — (no Runtime Agent) | — |
| Diagnostics: unknown route helper | ✅ | — (no Runtime Agent) | — |
| Diagnostics: wrong number of arguments | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Diagnostics: unknown method or variable on a class inheriting from a gem | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Diagnostics: reading an `@ivar` that is never assigned | ✅ [^ivar] | ⚠️ | — |
| Signature help: workspace, stdlib, route helpers | ✅ | ⚠️ (route helpers: —) | ⚠️ 1.0.0 |
| Find references, rename [^rename], workspace symbols | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Diagnostics: wrong argument *type* | ⚠️ [^argtype] | ⚠️ | ⚠️ 1.0.0 |
| Diagnostics across the whole project, not just open files | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Documentation (RDoc/YARD) in hover and completion [^doc] | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Semantic highlighting (local variable vs. method call), in `.rb` and in an ERB template's Ruby regions | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Completion: Active Record `Relation` API (`where`, `order`, `limit`) | ✅ | ✅ | — |
| Inlay hints (inferred types, parameter names) | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Code actions / quick fixes | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Go to type definition | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Call hierarchy (callers and callees) | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Document highlight (occurrences within a file) | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Completion of `@ivar` names after typing `@` | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Per-check diagnostic severity settings [^severity] | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Auto-`require` insertion [^autorequire] | — | — | ✅ |
| Signature help: active parameter highlighting [^activeparam] | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Model columns, associations and scopes before the application has booted | ✅ | ✅ | — |
| Completion, hover, definition and checks into installed gems | ✅ | ⚠️ | ⚠️ 1.0.0 |
| A partial's locals, and a misspelt call inside a template | ✅ | ⚠️ | — |
| Folding, selection by syntax, go to implementation, type hierarchy | ✅ | ⚠️ | ⚠️ 1.0.0 |

[^severity]: A severity can be lowered, raised or set to `none`, and a check
    that is off by default, such as `possible-nil`, can be switched on.

[^autorequire]: For the constants of the standard library, where no file of
    the project requires them yet. Not in a Rails application, which has
    loaded most of them.

[^activeparam]: Named keywords match independently of argument order. Excess, unknown and ambiguous arguments have no highlighted range; the signature text stays visible.

[^argtype]: Reported only where an RBS or RBI signature with one overload
    states the parameter's type, and both that and the argument's own type
    are plain classes.

[^ivar]: Not where something the analysis cannot follow may assign it, such as
    `instance_variable_set` or another controller drawing the same view.

[^rename]: A method a macro declared — `attr_accessor :name`,
    `delegate :title, to: :author` — is refused rather than renamed. The
    macro's argument is source the macro reads, not the method's name, so
    rewriting it also changes the ivar an `attr_*` returns, the second
    method `attr_accessor` declares, the label an `enum` uses for its
    scope and its stored mapping, or the method a `delegate` calls on
    its target (024.28).

[^doc]: Wherever a method, a class or a constant is named. In completion it
    is shown, with the signature, for the item you are looking at.

Rationale for each, and for the
Pylance features deliberately *not* planned, is in
[`docs/design/tasks/024-deferred-review-findings.md`](docs/design/tasks/024-deferred-review-findings.md)
(024.R3). [`docs/ROADMAP.md`](docs/ROADMAP.md) states the same plan
release by release, in terms of what each one lets you do.

Anyone changing this project should also read
[`docs/DOCUMENTATION_MAP.md`](docs/DOCUMENTATION_MAP.md): it lists which
documents — including the pages under `site/` — a given kind of change
makes stale, and which of those pairs a test already checks.

An unknown method is reported only where everything the receiver could
answer has been read: your own classes, Ruby's core, and the source of the
gems the project uses. For a model, a controller, a job or a mailer the
running application is asked as well, because Rails adds methods to those as
it boots. Where any of that is missing, nothing is said.

An undefined *variable* is not a separate row. In Ruby a bare identifier
that is not a local variable parses as a call on self, so a typo'd
variable is reported by the same check, under the same limitation. An
unassigned `@ivar` is genuinely different — Ruby returns `nil` rather
than raising — and has its own row.

A dash means the capability cannot apply in that environment. Usually
that is because it is defined by Rails data only the Runtime Agent can
supply: in an untrusted workspace the Agent deliberately does not start,
and outside a Rails app there is nothing for it to report. The two
`@ivar` rows are dashed for a different reason — they are scoped to ERB
views reached by Rails' controller/view convention, which a plain Ruby
project does not have. Either way, absent by design, not broken.

The ⚠️ column for plain Ruby is not a guess that it fails. Most of it
almost certainly works today. It carries 1.0.0 because guaranteeing it —
giving the Rails conventions an explicit boundary and specifying what a
non-Rails project should expect (`docs/design/tasks/024-deferred-review-findings.md`,
024.R1) — is one of the two things 1.0.0 is reserved for. The other is
publishing and verifying the remaining platforms. Until then, nothing in
that column is promised.

Versions in this table are read as: patch means nothing new was
announced — a user may well see something change, and usually does —
minor means a capability was announced, major means something a user
relied on stopped working. The full statement is in
[`docs/PUBLISHING.md`](docs/PUBLISHING.md).

Each ✅ corresponds to a row of [`docs/EXTENSION_CAPABILITIES.md`](docs/EXTENSION_CAPABILITIES.md),
which describes what the user does and what must happen, and is verified
by `core/spec/e2e/capabilities_spec.rb`. That suite runs in CI on Linux
against the Core's sources; the rows describe darwin-arm64 with the
bundled Core, and no workflow runs them there.
`vscode/scripts/verify-installed-extension.sh` checks the installed
extension end to end but is run by hand — no workflow invokes it.

## Status

`docs/design/tasks/001-*.md` through `023.8-*.md` are implemented (an
Apple Silicon Marketplace Preview has been published). See
`docs/RELEASE_CHECKLIST.md` (Japanese) and `docs/SUPPORT_MATRIX.md` for
details.

- LSP transport, didOpen/didChange/didClose, Hover/completion/signature
  help
- Prism-based declaration extraction and documentSymbol, with a
  persistent cache for warm starts
- Workspace indexing, definition, workspace/symbol, find references,
  rename
- Local type inference (`ovallsp/explainType`), RBS/RBI integration
- Runtime Agent process management (hello/status/snapshot/model/reload/
  shutdown) with exponential-backoff auto-restart and crash-loop
  protection
- Rails routes-derived `*_path`/`*_url` completion, signature help,
  definition
- Active Record model column/association type inference, Rails DSLs
  (enum/scope/delegate)
- Controller → view instance-variable propagation (ERB)
- Opt-in runtime type observation (Task 019)
- VSIX packaging, automatic Ruby environment resolution (mise/asdf/
  rbenv/Homebrew/PATH)
- Log redaction, protocol version negotiation
- Extension/Core version and protocol handshake, LanguageClient
  lifecycle management (Task 023)

When `core/bin/ovallsp` detects a Rails app (a `bin/rails` directly under
the workspace root), it starts the Runtime Agent on a background thread,
fetches route/model snapshots, and feeds them into completion/definition/
type inference (falling back to static-only features if there's no
Rails app, or the Agent fails to start).

For end-user information about the VS Code extension itself (install,
settings, troubleshooting), see
[`vscode/README.md`](vscode/README.md).

## Development

```bash
# Core Server
cd core
bundle install
bundle exec rspec

# VS Code Extension
cd vscode
npm install
npm run test:unit         # vscode-API-independent unit tests
npm run test:integration  # real Extension Development Host tests (downloads a VS Code binary)
```

## Security, and contributing

- [SECURITY.md](SECURITY.md) — how to report a vulnerability, and a past
  incident that affected source checkouts.
- External issues and pull requests are not accepted during the Preview;
  the note at the top of this file says why, and 1.0.0 is where that
  changes (`024.R10`). How the repository itself is developed is in
  [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).
