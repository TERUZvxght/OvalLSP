# Known limitations

[日本語版](KNOWN_LIMITATIONS.ja.md)

What OvalLSP does not do, or does less well than you might expect, in the
version this file ships with. What it does is in
[EXTENSION_CAPABILITIES](EXTENSION_CAPABILITIES.md), and what it runs on is
in [SUPPORT_MATRIX](SUPPORT_MATRIX.md).

One rule explains most of this page: **a wrong report is worse than a
missing one.** Where OvalLSP cannot tell whether something is a mistake, it
says nothing.

## What is not reported

- **A method your code defines while it runs.** `method_missing`,
  `define_method` with a computed name, `class_eval` with a string, and
  macros OvalLSP does not know are not followed. A class whose body does any
  of these is one whose methods are not all known, so a misspelled call on it
  is not reported either.
- **A misspelled call on a class of the standard library that Ruby does not
  load by itself**, such as `JSON.parze`. Hover, completion and signature help
  work there. The signatures those answers come from leave out methods that
  exist, so they are not used to say one does not. Ruby's own classes
  (`String`, `Array`, `Hash` and the rest) are
  checked. <!-- documents: 024.321 -->
- **A misspelled call on an `Object`**, which includes a call with no receiver
  at the top level of a file. What is on `Object` is whatever your process has
  loaded. <!-- documents: 024.290 -->
- **A misspelled call on a class whose gems are not all installed.** The
  methods a gem adds are read from the gem. While one that your lockfile names
  is missing, or while the gems are still being read after the editor starts,
  nothing is reported that a gem could make untrue. A project with no lockfile
  uses the gems its files `require`.
- **A wrong argument type, unless both sides are stated.** The expected type
  has to come from an RBS or RBI signature with one overload, and both types
  have to be plain classes. Argument counts are checked more widely.
- **A misspelled call on an attribute that other code assigns.** Once anything
  writes `settings.world = ...`, `settings.world` may hold more than its own
  class puts there.
- **A nil that might reach a call**, unless you turn it on: set
  `possible-nil` in `ovallsp.diagnostics.severities`. It is off because
  ordinary Ruby leaves most of these unchecked on purpose.
- **An unassigned `@ivar` in a view**, where something OvalLSP cannot follow
  may assign it: `instance_variable_set`, a callback from a gem, or another
  controller drawing the same view.
- **Files past the first 2,000**, when they are not open. The log says when
  this happens.

## Three answers that may surprise you

**Completion on a value that may be two things offers the methods of both.**
After `x = cond ? "s" : 1`, `x.` lists what `String` and `Integer` share first,
and then what only one of them has. The undefined-method check reports only what
neither has.

**What nothing gives a type is guessed, for offering only.** Inside
`def ship(order)`, `order.` offers what `Order` has, because of its name; with
no such class, it is the class that has every method called on `order` there, or
the methods any object has. A guess can be wrong, so hover does not show it, and
no report, rename or reference rests on it. Go to definition then lists every
method of the name, for you to choose from.

**A `private` inside a block is applied only where the block is known to run in
the class body.** `[1].each { private }` is; `helper { private }` is not, and the
methods after it are treated as public.

## Rename

Rename refuses, and changes nothing, where it cannot make the whole change:

- **A method that a macro other than `attr_*` or `scope` declares**, such as
  `enum` or `delegate`. The symbol there means more than the method's name:
  `delegate :name, to: :owner` also says which method of the owner is called.
- **A keyword parameter of a block.** Its name is what the callers of the block
  write, and they cannot be told.
- **A local whose name begins with an underscore and that a pattern binds**, as in
  `in [_a, _a]`: only such a name may be bound twice.
- **A name Ruby or an installed gem calls**, such as `initialize` or `to_s`.

A call on something whose type is not known may be of the renamed method or of
another. It is left as it is, and a message says where such calls are. Names
inside strings, such as `class_name: "Post"`, are not changed.

## `Add require`

The quick fix knows the standard library's constants. It is not offered in a
Rails application, which has loaded most of them already.

## Speed on large files and projects

Every edit reads the whole file again. In a file of a few hundred lines this is
not noticeable. In one of 5,000 lines, the first completion takes around half a
second and later ones a tenth to a quarter, and its diagnostics follow an edit by
a quarter to half a second. The diagnostics of an open file give way to the next
request and are begun again; after ten seconds of that they are finished first. No
other work that has started is interrupted. <!-- documents: 024.45 -->

After an edit, completion rests on what the other methods answered before it
until the diagnostics have worked them out again, so for a moment — a second or
two where hundreds of methods call each other — it can offer what the edit has
just made untrue. Completion also stops following calls after a fraction of a
second, and then offers less than hover would show.

Symbol search over the workspace waits for an index update that is under way,
and a query of one letter looks at every symbol. <!-- documents: 024.137 -->

## Platforms

- **The published extension is for macOS on Apple Silicon.** Linux, Windows,
  WSL, Dev Containers, Remote SSH and Intel Macs are not supported: nothing is
  published for them, and only the Core Server is tested on Linux.
- **The published extension is built for Ruby 3.4.** With another Ruby it uses
  the `prism` and `rbs` that Ruby has, says so in the Output channel, and is
  untested as a whole. Where Ruby has neither, an error names
  `gem install prism rbs`.
- The Core Server is inside the extension and is updated with it. One of your
  own, set in `ovallsp.server.path`, is checked for the protocol it speaks and
  never updated. If it does not match, you are told and the session continues;
  do not rely on its answers.

## With other Ruby extensions

VS Code shows the results of every active language server together. With another
Ruby server active you will see completions and definitions twice. See
[vscode/README.md](../vscode/README.md#known-conflicts-with-other-extensions).
