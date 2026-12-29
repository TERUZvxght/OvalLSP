# Roadmap

[日本語版](ROADMAP.ja.md)

What each planned release lets you do, in the order a user notices it.

A version number here is a promise about *what arrives together*, not a
date. Patch releases normally have no feature rows: they announce nothing new,
so there is nothing to list here — but they are where a promise already
made gets kept, and a capability row can appear or turn ✅ in one. See
[`PUBLISHING.md`](PUBLISHING.md) for what each position means.

Capability items below correspond to README's matrix; the 0.4.1 and 0.5.1 repairs add no capability row. The
reasoning behind each, and the Pylance features deliberately *not*
planned, are in
[`design/tasks/024-deferred-review-findings.md`](design/tasks/024-deferred-review-findings.md)
(024.R3).

## 0.4.0 — Refinements

- **Per-check severity settings.** `ovallsp.diagnostics.severities` lowers enabled checks to warning, information or hint, or suppresses them with none. Syntax errors can retain error. Removing overrides restores defaults; open and closed files refresh. Since 0.5.0 a severity can also be raised, and a check that is off switched on.
- **Auto-`require` insertion.** A quick fix for constants of the standard library, without a diagnostic; the whole of it, in any project that is not Rails, since 0.5.0.
- **Signature help highlights the matching parameter.** Keywords match by name regardless of order; excess, unknown and ambiguous arguments have no highlighted range. See the [capability table](EXTENSION_CAPABILITIES.md) for S4, G20 and Q4.

## 0.4.1 — Performance, concurrency and test isolation

This patch records partial repairs to existing guarantees, not new capability promises.

- Share parsed trees and receiver types across diagnostic checks; retain index memos for body edits with unchanged inputs.
- Remove the outer-lock wait for workspace symbol search; retain internal synchronization and acknowledge remaining search cost.
- Isolate minimal Rails fixtures per example and permit the real Rails integration file to run in parallel; keep CI at one worker.

Residual work on 024.38, 024.39, 024.45, 024.62, 024.71 and 024.137 remains open toward 1.0.0.

## 0.5.0 — Everyday use

- **Reads your gems.** Installed gems are read from their sources, so they complete, hover, jump and are checked, with or without a lockfile.
- **Does not wait for the application.** A model's columns, associations and scopes come from `db/schema.rb` and the class bodies.
- **Reads a template with what draws it.** A partial's locals have types, and a misspelt call in a template is reported.
- **New things to do.** Folding, selection by syntax, go to implementation, the type hierarchy, an `end` as you type, and more quick fixes.

What remains visible to a user is in [KNOWN_LIMITATIONS](KNOWN_LIMITATIONS.md).

## 0.5.1 — Mistakes on a String

This patch keeps a promise 0.5.0 made, and announces nothing new.

- A misspelt method on a `String` is reported in projects whose bundle has `prism`, which `minitest` 6 brings.
- Methods added with `Module.new { def ... end }` are completed, shown on hover and checked.
- What a method that returns `enum_for` without a block yields is no longer taken for a `String`.

## 1.0.0 — Guarantees, not features

This release adds no capability. It removes the two
asterisks in README's matrix instead:

- **Every platform we publish for is verified**, not just Apple Silicon —
  `darwin-x64`, `win32-x64`, `linux-x64` (024.R4).
- **A plain Ruby project is guaranteed**, not only a Rails one. Individual fixtures, including finite auto-require, verify parts of
  it; complete plain Ruby workspace coverage is still unverified (024.R1).

Until then, every ✅ in README's matrix means "verified on macOS Apple
Silicon, in a Rails project, with the bundled Core" — and nothing else is
promised.
