# Extension capabilities: what "working" means

[日本語版](EXTENSION_CAPABILITIES.ja.md)

This document exists because the extension shipped several versions in a
row that installed cleanly, started cleanly, reported healthy status, and
did almost nothing a user would notice. Every check we had answered a
question no user asks: does the process start, does the payload hash
match, does the suite pass. None answered *does completion produce items
when I type a dot*.

So this is the list of things that must actually work, phrased as what a
user does and what they must see. Each row is verified end to end against
a real Rails application, or the isolated plain Ruby fixtures for G20/Q4,
by `core/spec/e2e/capabilities_spec.rb`, driving
the real Core over stdio the way the extension does — waiting for the
Runtime Agent and the cold index, then asking.

**A capability with no E2E row is not a capability. A capability whose
row is skipped is not shipped.** If a row cannot pass yet, it stays in
this document marked `NOT YET` with the reason, so the gap is visible
rather than merely absent.

G20 and Q4 additionally drive isolated plain Ruby workspaces. These source-level Core checks do not replace the packaged extension-host release gate.

## The environment this guarantee covers

Except for Q4's explicit plain Ruby scope, the rows below describe this environment:

- a **Rails application** (`bin/rails` and `config/environment.rb`
  present), opened as a **trusted** workspace, on **darwin-arm64**, with
  the extension's own bundled Core.

That is what the rows describe. It is not, today, where CI runs them --
see "How these are verified" below, which states exactly what runs where. A
complete plain Ruby project is not covered by the limited G20/Q4 fixtures.
The full plain Ruby experience remains roadmap item 024.R1 for 1.0.0.

Untrusted workspaces stay as described at the end of this document: the
Runtime Agent does not start, and every Rails-derived capability degrades
to its static-only answer by design. Until 0.2.0 there was one exception
that was a defect rather than a degradation; it is fixed, and the closing
section says which.

## How these are verified

Two layers, because they are two different claims:

1. `core/spec/e2e/capabilities_spec.rb` drives a real Core over stdio
   against a real Rails app and checks every row below. Set
   `OVALLSP_E2E_CORE_BIN` to the Core *inside a built VSIX* to verify the
   artifact users install rather than the sources it was built from.
2. `vscode/scripts/verify-installed-extension.sh <vsix> <workspace>`
   installs that VSIX into a throwaway VS Code, opens a Rails folder, and
   confirms VS Code lists it, activates it, spawns Core and the Runtime
   Agent, and leaves nothing behind on exit.

The second layer exists because the first cannot see the failure that
looks most like "the extension does nothing": an extension present on
disk but not registered with VS Code, which never loads and never logs.
This project has been in that state.

**What actually runs where, as of 0.3.2.** Layer 1 runs in CI on
`ubuntu-latest`, against `core/bin/ovallsp` — the sources — because no
workflow sets `OVALLSP_E2E_CORE_BIN`. The same CI runs the extension's
integration suite against a packaged-layout Core on Linux (since 0.2.17),
and on every push vendors the Core on an Apple Silicon runner and drives
it through `scripts/vsix_semantic_smoke.rb` (since 0.3.2, the
`Packaged Core (darwin-arm64)` job); the release workflow runs the same
smoke against the built VSIX. Layer 2 is run by hand; no workflow invokes
it. So the rows below are verified continuously on Linux against the
sources, and on darwin-arm64 against a packaged Core only by the smoke
check, which is narrower than either layer. Closing that needs no new
infrastructure: the gap is layer 1 against the packaged Core on that
runner, which is what `OVALLSP_E2E_CORE_BIN` above is for. Doing it per
published target is 024.R4.

`core/spec/e2e/capability_coverage_spec.rb` keeps this document and the
suite in step: every row must have an example, every example a row.

## Status legend

- **PASS** — verified by an E2E row that fails if the behaviour breaks.
- **NOT YET** — specified, has an E2E row, currently failing or pending.
  The extension is not claimed to do this. If the row is *pending* rather
  than failing, its `pending`/`skip` message must contain the words
  `NOT YET`: CI fails the build on any skipped example in this suite that
  does not say so,
  because a suite that skips itself for want of rails/sqlite3 would
  otherwise report every capability as shipped, and that string is what
  tells a deliberate gap apart from a broken environment
  (`.github/workflows/ci.yml`, `core/spec/meta/ci_skip_guard_spec.rb`).

## Baseline: the extension is actually running

| # | What the user does | What must happen | Status |
|---|---|---|---|
| B1 | Opens a Ruby file in a Rails project | Core starts and answers `initialize` | PASS |
| B2 | Waits a moment | `ovallsp/status` reaches `ready-rails` in a Rails app (`ready` elsewhere) | PASS |
| B3 | Closes the window | No Core, Runtime Agent, or runner process survives | PASS |

## Hover: what is this expression?

| # | What the user does | What must happen | Status |
|---|---|---|---|
| H1 | Hovers a local assigned from a constructor (`w = Widget.new`) | `Widget` | PASS |
| H2 | Hovers a local assigned from an Active Record finder (`a = Article.find(id)`) | `Article` | PASS |
| H3 | Hovers an `@ivar` in a view whose controller action assigned it | the action's inferred type | PASS |
| H4 | Hovers a literal (`"s"`, `1`, `[1]`) | `String`, `Integer`, `Array[Integer]` | PASS |
| H5 | Hovers a method call | its parameter list, spelled as declared (`documented(first, second = 1)`) | PASS |
| H6 | Hovers an expression nested in a keyword argument, array, hash, `case`, `while` or `return` | that expression's own type, not the enclosing structure's | PASS |
| H7 | Hovers a *call written with a receiver* to a method declared with an RDoc/YARD comment above it | the comment appears in the hover, below the type | PASS |
| H8 | Hovers an `@ivar` assigned in another method of the same class | its type; and nothing where two methods assign it types that disagree | PASS |

## Completion: the single most-used feature

| # | What the user does | What must happen | Status |
|---|---|---|---|
| C1 | Types `s.` where `s` is a String | stdlib methods (`upcase`, `split`, …) | PASS |
| C2 | Types `w.` where `w` is a workspace class instance | that class's own instance methods | PASS |
| C3 | Types `article.` where `article` is an Active Record instance | the model's columns and associations | PASS |
| C4 | Types `article.` where `article` is an Active Record instance | Active Record's own instance API (`save`, `update`, `destroy`, `valid?`, …) | PASS |
| C5 | Types `Article.` (a constant) | Active Record's class API (`all`, `find`, `where`, `create`, `new`, …) | PASS |
| C6 | Types `Widget.` where Widget is a workspace class | that class's own singleton methods (`def self.build`) | PASS |
| C7 | Types `article_` in a view | both route-helper forms that match it (`article_path`, `article_url`) | PASS |
| C8 | Accepts a completion for a method whose parameters are known | the call is written out with each parameter as a tab stop (`takes_two(first, second)`) | PASS |
| C9 | Accepts a completion for a method that takes nothing | the bare name, no parentheses | PASS |
| C10 | Accepts a completion for a method that takes arguments of unknown shape | `where($1)` — parentheses opened, cursor inside | PASS |
| C11 | Types `post.` or `@post.` inside an ERB template, where the template itself assigns `post` or a controller action assigns `@post` | the model's members, resolved from the template's Ruby regions rather than its HTML — the `@ivar` from the controller action that assigned it, as hover already did. | PASS |
| C12 | Types `Art` with no receiver in front of it | workspace classes, the locals in scope, and the methods callable at that position | PASS |
| C13 | Highlights a completion candidate declared with an RDoc/YARD comment, *in the list a receiver produced* | the comment appears as the item's documentation | PASS |
| C14 | Types `self.` inside a method body | the members of whatever `self` is *there* — the class's instance methods inside `def x`, its singleton methods inside `def self.x` and inside `class << self` | PASS |
| C15 | Types `@` inside a method | the instance variables the class assigns anywhere, not only the ones this method assigns | PASS |
| C16 | Types `.` after a chained relation — `Post.where(...).order(:id).` | the relation's own members, not nothing: the chain keeps its type past the second link | PASS |
| C17 | Types `Shop::` | the classes, modules and constants `Shop` holds, and nothing else | PASS |
| C18 | Types inside the parentheses of a call that takes keywords | the keyword arguments not yet given (`beta:`) | PASS |
| C19 | Types `article.` where nothing of the application is running | the columns `db/schema.rb` gives the model and the associations its class declares | PASS |
| C20 | Types `.` after an object whose class comes from an installed gem | the methods the gem's source defines | PASS |
| C21 | Types `.` after a query of a model, whether or not the application is running | the model's scopes and class methods, beside what every query answers | PASS |
| C22 | Types `.` after a local that a partial is given (`article.` in `_article.html.erb`) | the members of what the `render` calls that draw the partial pass it | PASS |
| C23 | Types `.` after a parameter nothing gives a type (`def ship(order)`, then `order.`) | the members of the class its name names (`Order`), or of the class that has everything the method calls on it; failing both, what every object answers. An offer to choose from: nothing is reported on the strength of it | PASS |

C4, C5 and C6 were all broken and are now fixed. C5/C6 shared one cause:
a bare constant inferred as `Unknown`, so nothing downstream ever saw a
class receiver. C4/C5 shared another: a model's ancestors above
`ApplicationRecord` are outside the workspace and have no signatures, so
Active Record's own API was invisible. The Runtime Agent now reports that
API from the really-loaded classes — once for all models, not per model —
which is what it is for.

## Go to definition

| # | What the user does | What must happen | Status |
|---|---|---|---|
| D1 | Go to definition on a call to a workspace method, with or without a receiver in front | jumps to its `def` | PASS |
| D2 | Go to definition on an Active Record column/association | jumps to the owning model class | PASS |
| D3 | Go to definition on a stdlib method | jumps into the RBS declaration | PASS |
| D4 | Go to **type** definition on an expression | jumps to the class the expression evaluates to, not to the method that produced it | PASS |
| D5 | Go to type definition where the type is not known, or is not a workspace class | nothing, rather than the nearest name that looks right | PASS |
| D6 | Go to definition on a local, a parameter or an `@ivar` | where it is assigned or declared | PASS |
| D7 | Go to definition on `super`, on `&:name`, or on the method a callback names | the method that will be called | PASS |
| D8 | Go to definition on the string of a `require_relative` or a `render` | the file it names | PASS |
| D9 | Go to implementation on a class or a method | every subclass, or every place below the class that writes the method again | PASS |
| D10 | Go to definition on a method called on something of unknown type | every method of that name, the workspace's own first; nothing where the type is known and has no such method | PASS |

## Diagnostics

| # | What the user does | What must happen | Status |
|---|---|---|---|
| G1 | Writes a syntax error | a parse diagnostic at that position | PASS |
| G2 | Calls a method that does not exist on a **workspace class** | "has no method named" | PASS |
| G3 | References a route helper that does not exist | "no route named" | PASS |
| G4 | Calls a method that does not exist on an **Active Record model** | "has no method named" | PASS |
| G5 | Calls a method with the wrong **number of arguments** | "takes N arguments, but M given" | PASS |
| G6 | Calls a Rails DSL in a class whose superclass is a gem constant (`< Rails::Application`) | nothing — the class's real method set is unknown here | PASS |
| G7 | Calls a DSL in a class whose superclass is an expression (`< ActiveRecord::Migration[8.1]`) | nothing | PASS |
| G9 | Writes an ERB template that calls a method on a local | nothing about HTML — the Ruby regions are analysed, not the template text | PASS |
| G10 | Writes `<%= yield %>` in a layout | nothing — legal in a template, even though the extracted Ruby is top level | PASS |
| G11 | Calls a method on an argument (`User.find(params[:id])`) | nothing — the inner call belongs to its own receiver | PASS |
| G12 | Has a file open from before the Runtime Agent reported routes | the route diagnostic clears once routes arrive, without touching the file | PASS |
| G13 | Reopens a class that lives in a gem (`test/test_helper.rb`'s `ActiveSupport::TestCase`) | nothing — the workspace does not own that class, whatever the static chain says | PASS |
| G14 | Writes a test that inherits from a reopened gem class (`class FooTest < ActiveSupport::TestCase`) | nothing — the reopen is in the chain, not just at the receiver | PASS |
| G15 | Passes an argument whose type cannot be the one an RBS/RBI signature declares | it is reported, on the argument rather than on the whole call | PASS |
| G16 | Reads an `@ivar` in a view that no controller action or callback assigns | it is reported | PASS |
| G17 | Has a mistake in a file present before the server started and never opened | it is reported anyway | PASS |
| G18 | Calls a method that does not exist on a class inheriting from a gem | it is reported — the running application's own class list is what makes the receiver knowable | PASS |
| G19 | Calls a method that does not exist on a chained relation | **nothing is reported** — a relation reaches `ActiveRecord::AttributeMethods`, which answers at call time, so a report there would be a wrong answer | PASS |
| G20 | Changes `ovallsp.diagnostics.severities` | enabled checks can be downgraded or suppressed with `none`; open and closed diagnostics refresh without editing files; removing overrides restores defaults | PASS |
| G21 | Calls a misspelt method on a value of a core class, or misspells a local | it is reported, in a plain Ruby project too | PASS |
| G22 | Switches `possible-nil` on in `ovallsp.diagnostics.severities` | a call on something that may be nil is reported, and stops being where the code has ruled nil out | PASS |
| G23 | Misspells a call inside a controller, a job or a mailer of a trusted, running application | it is reported; what the framework and the installed gems add as the application boots is not | PASS |
| G24 | Misspells a call on an instance variable, or on what is taken from one, inside an ERB template | it is reported, where only one controller draws the template | PASS |

G4 used to follow from the same missing-ancestor problem as C4 and is now
closed: the Runtime Agent reports what each model actually responds to,
so a model counts as a closed receiver — unless it defines
`method_missing`, or its columns could not be read, in which cases the
check stays silent rather than guessing.

G5 is deliberately narrow. It reports only when the receiver resolves to
exactly one source declaration, the call passes no splat or `...`, and
the declaration takes no `*rest`. Everything else says nothing: a false
"wrong number of arguments" on code that runs would be worse than no
arity checking.

Argument *type* checking became a row in 0.2.0 (G15), on the same terms:
it says nothing unless the declared type comes from an RBS/RBI
declaration, the signature has exactly one overload, both types are plain
classes, and the argument is not an expression whose own type this cannot
settle. Everything it declines is listed under the non-goals below.

## Signature help

| # | What the user does | What must happen | Status |
|---|---|---|---|
| S1 | Types `(` after a workspace method | its parameter list | PASS |
| S2 | Types `(` after a stdlib method | the RBS overload label | PASS |
| S3 | Types `(` after a route helper | the helper's required parts | PASS |
| S4 | Moves the cursor within a parenthesized call | highlights the matching positional/rest or named keyword parameter; no parameter range for excess, unknown or ambiguous arguments | PASS |
| S5 | Writes arguments without parentheses: `link_to "Home", ` | the same signature, with the parameters named as they are declared | PASS |

## Semantic highlighting

| # | What the user does | What must happen | Status |
|---|---|---|---|
| T1 | Reads `foo` where it is a local variable, and `foo` where it is a call on self | the two are coloured differently, in `.rb` and in an ERB template's Ruby regions alike | PASS |

## Workspace-wide

| # | What the user does | What must happen | Status |
|---|---|---|---|
| W1 | Find All References on a workspace method | every call site, across files, and the places that name it without calling it: `before_action :name`, `map(&:name)`, `send(:name)`, `alias`, `super` | PASS |
| W2 | Rename a workspace method declared with `def` | every call site is rewritten, with the places that only name it and every override of it | PASS |
| W3 | Workspace symbol search | matching classes and methods | PASS |
| W4 | Renames what `attr_accessor`, `attr_reader` or `attr_writer` declares, from the macro, a call or the instance variable | the macro's word, the reader, the writer and the instance variable change together | PASS |
| W10 | Renames what another macro declares (`delegate`, `enum`, …) | nothing is edited, and the editor says which macro and why: its argument means more than the method's name | PASS |
| W11 | Renames a class that is found by its file's name, under `app/` | its file is renamed with it, and the directory of what it holds | PASS |
| W5 | Opens the call hierarchy on a workspace method | its callers, across files, each with the range of the call inside the calling method | PASS |
| W6 | Expands the outgoing side | the methods that method calls, each with the range of the call | PASS |
| W7 | Renames a local that a method or block parameter declares | the declaration is rewritten with the uses | PASS |
| W12 | Renames a method's keyword parameter, where it is declared, used or passed | the parameter, its uses in the method, what callers write (`total(tax: 1)`, `new(tax: 1)`, `super(tax: 1)`, `total(tax:)`) and the overrides that take it change together | PASS |
| W8 | Opens the type hierarchy on a class | what it is built from, and what is built from it, one step at a time | PASS |
| W9 | Asks for the calls out of a method that uses `super`, `send(:name)`, `map(&:name)` or `Foo.new` | the methods those reach are listed with the ones called by name | PASS |

## In the current file

Occurrences within the open file, answered without touching the
workspace-wide reference index — the editor asks on every cursor move,
and that index's rebuild is O(workspace).

| # | What the user does | What must happen | Status |
|---|---|---|---|
| F1 | Puts the cursor on a local variable | every occurrence of that local, in that file, highlighted — and not a same-named local in another scope | PASS |
| F2 | Puts the cursor on a method name | its declaration and its call sites in that file, highlighted, with the write/read distinction the protocol carries | PASS |
| F3 | Folds the code, or expands the selection | folds end above the line that closes them; a selection grows from the word to the expression around it | PASS |
| F4 | Presses Enter after `def go` or `[1].each do` | the `end` it still needs is written below, and only when it is missing | PASS |

## In the editor's margins

What the type engine already answers on hover, shown where the code is.

| # | What the user does | What must happen | Status |
|---|---|---|---|
| I1 | Opens a file with local variables | the inferred type appears after each assignment, and nowhere the type is not known | PASS |
| I2 | Opens a file with calls to workspace methods | each argument carries the parameter name it is being passed as | PASS |
| I3 | Opens a file that calls `Foo.new(1, 2)` or assigns `a, b = 1, "x"` | the names `initialize` gives its parameters, and a type after each of the assigned names | PASS |

## Quick fixes

A diagnostic that only names a problem leaves the work to the reader.
Each of these is offered **only where the edit it would make is
defined** — a fix that guesses is a wrong edit applied with one click.

| # | What the user does | What must happen | Status |
|---|---|---|---|
| Q1 | Invokes the quick fix on an unknown method | a `def` for it is inserted into the class the call was made on | PASS |
| Q2 | Invokes it on an unknown route helper | the name is replaced with the closest helper the application actually has | PASS |
| Q3 | Invokes it on a call with too many arguments | the surplus arguments are removed; with too *few*, nothing is offered, because there is no value to write | PASS |
| Q4 | Requests a quick fix on a constant of the standard library that no file of the project requires | offers `Add require`, among the requires the file has, without a diagnostic; not in Rails, and not again after applying it | PASS |
| Q5 | Invokes the quick fix on a misspelt method or constant | the name is replaced with the closest one there is | PASS |
| Q6 | Invokes it on an unknown method called on a class, or with no receiver | a `def self.` or a `def` is inserted, above `private` where the call comes from outside | PASS |

G20's overrides raise, lower or suppress a check, and switch on one that is off by default (G22). Q4 is not offered in a Rails application, which has loaded most of them, nor where the project declares a constant of the name; what newer Rubies ship as gems (`CSV`, `BigDecimal`) is offered only where the lockfile has it. Versioned edits require client support; the current VS Code client drops the supplied version during conversion, so stale-edit refusal is not guaranteed.

## What this document deliberately does not promise

- Type checking in the sense a static type checker means it. Types follow
  the flow of the code and narrow with its conditions, but nothing asks for
  every branch of a `case` to be handled, and a call whose argument's type
  is not certain is left alone rather than guessed at.
- Syntax colouring. A TextMate grammar decides how a file is tokenised
  for display, which is a presentation concern and not what this engine
  knows anything about; VS Code's bundled Ruby extension already
  associates `.erb`, and other Ruby extensions ship grammars of their
  own. Registering another would collide with them for no gain.
  *Semantic* highlighting is a different thing and ships as of 0.2.0
  (T1 above): it layers meaning this engine actually has — whether `foo`
  is a local variable or a call on self — over whatever grammar is in
  use, in `.rb` files and in an ERB template's Ruby regions alike.
- Anything about a Ruby file outside a workspace folder.
- **Anything at all, when the Ruby chosen for a workspace folder cannot
  load what the Core needs.** As of 0.2.10 the extension checks, before
  starting the Core Server, whether that interpreter can load either this
  build's bundled `prism`/`rbs` or its own; if neither, the Core Server is
  **not started** for that folder and an error notification says so. Every
  capability in this document is absent there, which is the point: the
  Core would fail on `require`, and four documents had said this extension
  stops in that case while it did not (`024.55`). The post-start version
  handshake still reports and keeps running — a different check, with a
  different failure mode, and `docs/KNOWN_LIMITATIONS.md` describes it.
- Anything while the workspace is untrusted: the Runtime Agent does not
  start, so the capabilities that need the application running (C4, C5, C7,
  G3, G4, G12, S3) degrade to their static-only answer by design. That
  included one defect rather than a degradation until 0.2.0: G3's check
  reported *every* `*_path`/`*_url` call as a missing route, because an
  empty route table answered "no such route" rather than "I do not know".
  It now says nothing until a route table has been loaded (024.24).
