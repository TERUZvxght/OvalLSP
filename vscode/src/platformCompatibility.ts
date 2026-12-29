import * as fs from 'fs';
import * as path from 'path';
import { execFile } from 'child_process';

// ADR-0005: a packaged VSIX's bundled `core/vendor/bundle` (ADR-0004)
// contains native extensions specific to whatever Ruby engine/version/OS/CPU
// ran `bundle install` at packaging time (`vscode/scripts/copy-core.js`,
// which writes `core/PLATFORM_MANIFEST.json`). `core/bin/ovallsp` itself
// already refuses to load an incompatible vendor directory
// (`Ovallsp::VendorCompatibility`) -- this module is the same check run
// *before* even spawning Core, so an incompatible combination shows up as a
// clear VS Code error/Output message instead of Core silently degrading (or,
// pre-ADR-0005, crashing undiagnosably) after the fact.

export interface PlatformManifest {
  rubyEngine: string;
  rubyVersionMajorMinor: string;
  rubyPlatform: string;
}

export interface CompatibilityResult {
  compatible: boolean;
  reason?: string;
  /**
   * Set when the combination works but not the way the VSIX intended --
   * the bundled payload does not apply and the user's own Ruby is
   * carrying `prism` and `rbs` instead. Worth an Output line and not
   * worth an error toast.
   */
  note?: string;
}

function readManifest(extensionRoot: string): PlatformManifest | undefined {
  const manifestPath = path.join(extensionRoot, 'core', 'PLATFORM_MANIFEST.json');
  if (!fs.existsSync(manifestPath)) {
    return undefined;
  }
  try {
    return JSON.parse(fs.readFileSync(manifestPath, 'utf8')) as PlatformManifest;
  } catch {
    return undefined;
  }
}

/** The Ruby ("3.4") the bundled payload was built for, if there is one. */
export function bundledRubyVersion(extensionRoot: string): string | undefined {
  return readManifest(extensionRoot)?.rubyVersionMajorMinor;
}

export interface RubyIdentity {
  engine: string;
  version: string;
  platform: string;
}

export type RubyIdentityQuery = (rubyCommand: string, cwd?: string) => Promise<RubyIdentity>;

/**
 * The real implementation; injectable so unit tests never spawn a
 * process. `cwd` matters, not just as a nicety: rbenv/asdf/mise version-
 * manager shims pick *which* installed Ruby version to actually run
 * based on the current working directory's own `.ruby-version`/
 * `.tool-versions` (absent an env var override) -- found by independent
 * review (Task 023.8, a second re-review round) that omitting it here
 * silently queries whatever Ruby the *extension host's own* ambient cwd
 * happens to resolve to, not the workspace folder's pinned version.
 * Reproduced directly: the same `~/.rbenv/shims/ruby` reports a
 * genuinely different `RbConfig::CONFIG["bindir"]` depending solely on
 * which directory it's invoked from, when different workspace folders
 * pin different Ruby versions via their own `.ruby-version`.
 */
/**
 * The working directory to spawn `rubyCommand` from, or `undefined`.
 *
 * `cwd` is the workspace folder on purpose -- a version manager's shim
 * reports a different `bindir` depending on which directory it is invoked
 * from, which is the whole reason these queries take one. But libuv's
 * Windows path search checks the **cwd before PATH**, so spawning a bare
 * `ruby` from the workspace folder would run a `ruby.exe` the workspace
 * happens to contain -- before the user has trusted it.
 *
 * The two cases separate cleanly: a bare command name is what
 * `resolveRuby` falls back to when it found no version manager at all, so
 * there is no shim for the cwd to influence and nothing is lost by
 * dropping it. An absolute path is not searched for, so it keeps its cwd.
 *
 * POSIX is unaffected either way (`execvp` does not search the cwd); the
 * rule is applied on every platform rather than behind a `win32` check,
 * because a rule that only runs where nobody tests it is not a rule.
 */
export function spawnCwd(rubyCommand: string, cwd?: string): string | undefined {
  return path.isAbsolute(rubyCommand) ? cwd : undefined;
}

export function queryRubyIdentity(rubyCommand: string, cwd?: string): Promise<RubyIdentity> {
  return new Promise((resolve, reject) => {
    execFile(
      rubyCommand,
      ['-e', 'print [RUBY_ENGINE, RUBY_VERSION, RUBY_PLATFORM].join("|")'],
      { timeout: 5000, cwd: spawnCwd(rubyCommand, cwd) },
      (err, stdout) => {
        if (err) {
          reject(err);
          return;
        }
        const [engine, version, platform] = stdout.trim().split('|');
        resolve({ engine, version, platform });
      }
    );
  });
}

export interface RubyConfigPaths {
  /** `RbConfig::CONFIG["bindir"]` -- the directory containing the *real* ruby binary. */
  bindir: string;
  /** `RbConfig::CONFIG["libdir"]` -- the directory containing the real `libruby`. */
  libdir: string;
}

/**
 * Fixes a real, reproduced bug (Task 023.8, found by independent
 * review): a vendored native extension (prism.bundle/rbs_extension.bundle,
 * ADR-0004) records an absolute, non-relocatable `libruby` dependency
 * path baked in at packaging time (standard rbenv/ruby-build
 * `--enable-shared` behavior on macOS, confirmed via `otool -L`/`-l`: no
 * `LC_RPATH` fallback), which fails to load under any *other* Ruby
 * installation -- even one just as compatible by ADR-0005's own
 * engine/version/platform check. Reproduced directly: a `prism.bundle`
 * vendored under one Ruby 3.4.x raises `LoadError: linked to
 * incompatible .../libruby.3.4.dylib` under a different Ruby 3.4.x
 * install at a different absolute path.
 *
 * This went through two failed designs before landing here, both found
 * by directly reproducing the fix rather than trusting it in the
 * abstract:
 *
 * 1. Deriving `<prefix>/lib` from `rubyCommand`'s own path shape
 *    (`<prefix>/bin/ruby`) -- wrong for mise/asdf/rbenv, whose
 *    `rubyResolver.ts` strategies all resolve to a *shim* script (e.g.
 *    `~/.rbenv/shims/ruby`), not a real per-version binary, so the
 *    derived directory never actually contained `libruby` for exactly
 *    the highest-priority, most common resolution paths.
 * 2. Querying `RbConfig::CONFIG["libdir"]` from the resolved command
 *    (correctly shim-agnostic) and setting `DYLD_LIBRARY_PATH` on the
 *    spawned child's environment -- but still spawning the *shim*
 *    itself as the command. Reproduced directly that this silently does
 *    nothing: macOS strips `DYLD_*` environment variables for any
 *    process launched through `/bin/bash` (confirmed directly -- even a
 *    trivial `#!/bin/bash` script loses `DYLD_LIBRARY_PATH` before its
 *    own body runs, let alone whatever it execs afterward), and rbenv's/
 *    asdf's/mise's shims are themselves bash scripts that ultimately
 *    `exec` the real interpreter through one or more further bash hops
 *    (rbenv's shim execs `rbenv exec`, itself a bash script).
 *    `DYLD_LIBRARY_PATH` set on the *shim's* spawn environment never
 *    survives to reach the real `ruby` process at all.
 *
 * The fix that actually works, verified the same way: query
 * `RbConfig::CONFIG["bindir"]` *alongside* `libdir` from the resolved
 * (possibly-shim) command, then spawn `<bindir>/ruby` -- the real
 * binary -- directly for the long-running Core Server process, bypassing
 * the shim (and its bash hops) entirely, with `DYLD_LIBRARY_PATH` set to
 * `libdir`. Since the real binary is what dyld loads directly (no
 * intervening bash process to strip the environment), the env var is
 * honored. The one-time shim invocation to ask this question is the
 * only place the shim script itself still runs.
 */
// `cwd` must be the *workspace folder's* own directory, not omitted --
// found by independent review (a second re-review round on this same
// fix): rbenv/asdf/mise shims resolve which installed Ruby version to
// actually run based on the current working directory's own
// `.ruby-version`/`.tool-versions`, so querying without `cwd` silently
// asks whatever Ruby the *extension host's own* ambient working
// directory resolves to -- a different, wrong interpreter entirely (not
// merely a DYLD/native-extension problem) whenever a workspace folder
// pins a different Ruby version than that ambient default. Reproduced
// directly: the same shim path returns a different `bindir`/`libdir`
// pair depending solely on which directory it's invoked from.
export function queryRubyConfigPaths(rubyCommand: string, cwd?: string): Promise<RubyConfigPaths> {
  return new Promise((resolve, reject) => {
    execFile(
      rubyCommand,
      ['-e', 'print [RbConfig::CONFIG["bindir"], RbConfig::CONFIG["libdir"]].join("|")'],
      { timeout: 5000, cwd: spawnCwd(rubyCommand, cwd) },
      (err, stdout) => {
        if (err) {
          reject(err);
          return;
        }
        const [bindir, libdir] = stdout.trim().split('|');
        resolve({ bindir, libdir });
      }
    );
  });
}

/**
 * Checks whether `rubyCommand` is compatible with the extension's own
 * bundled `core/vendor/bundle`, if any. Compatible whenever:
 *  - there's no bundled `core/PLATFORM_MANIFEST.json` at all (a
 *    monorepo-relative dev checkout, or an older pre-ADR-0005 VSIX — see
 *    `Ovallsp::VendorCompatibility`'s own docs for why this direction is
 *    deliberately permissive), or
 *  - the manifest's engine/major.minor-version/platform all match what
 *    `rubyCommand` actually reports.
 *
 * A `rubyCommand` that can't even be queried (not on PATH, doesn't
 * understand `-e`) is reported as *incompatible* with a reason describing
 * the query failure — this function's whole job is "is it safe to hand
 * this Ruby the bundled vendor payload", and a Ruby that can't answer a
 * basic version query isn't something that should be treated as a match by
 * default.
 */
// The oldest the Core's suite passes on, which Ruby 3.4.0 ships. Ruby 3.3
// ships ones too old to read a file with, and they load without complaint.
const MINIMUM_PRISM = '1.2';
const MINIMUM_RBS = '3.8';

/**
 * Whether this Ruby can `require` the two gems the Core actually needs, at
 * a version it works with.
 *
 * Injectable for the same reason `queryRubyIdentity` is: a unit test must
 * not spawn a process.
 */
export type RuntimeDependencyProbe = (rubyCommand: string, cwd?: string) => Promise<boolean>;

export function probeRuntimeDependencies(rubyCommand: string, cwd?: string): Promise<boolean> {
  return new Promise((resolve) => {
    execFile(
      rubyCommand,
      ['-e', `gem 'prism', '>= ${MINIMUM_PRISM}'; gem 'rbs', '>= ${MINIMUM_RBS}'; require 'prism'; require 'rbs'`],
      { timeout: 15000, cwd: spawnCwd(rubyCommand, cwd) },
      (err) => resolve(!err)
    );
  });
}

export async function checkBundledCoreCompatibility(
  extensionRoot: string,
  rubyCommand: string,
  queryIdentity: RubyIdentityQuery = queryRubyIdentity,
  cwd?: string,
  probeDependencies: RuntimeDependencyProbe = probeRuntimeDependencies
): Promise<CompatibilityResult> {
  const manifest = readManifest(extensionRoot);
  if (!manifest) {
    return { compatible: true };
  }

  let identity: RubyIdentity;
  try {
    identity = await queryIdentity(rubyCommand, cwd);
  } catch (err) {
    // **Not fatal on its own, since 0.2.10.** This branch is reached when
    // the identity query merely *fails* -- its `execFile` has a 5 s
    // timeout, against 15 s for the dependency probe, and on darwin it
    // runs concurrently with `queryRubyConfigPaths`, so a version-manager
    // shim on a cold cache can exceed it. Before this release the verdict
    // only produced a toast and the session worked; now it decides
    // whether to start at all, and a 5-second hiccup must not mean no
    // language server.
    //
    // What the Core actually needs is `prism` and `rbs`. Ask, exactly as
    // the payload-mismatch path below does, and only refuse when that
    // also fails.
    if (await probeDependencies(rubyCommand, cwd)) {
      return {
        compatible: true,
        note:
          `Could not determine the version of the Ruby interpreter "${rubyCommand}" (${err}), so the bundled ` +
          'native dependencies could not be matched against it. That Ruby has prism and rbs of its own, which ' +
          'is what the Core needs, so OvalLSP is running against those.'
      };
    }

    return {
      compatible: false,
      reason:
        `could not determine the version of the Ruby interpreter "${rubyCommand}" (${err}), and it could not ` +
        'load prism and rbs of its own either.'
    };
  }

  const [major, minor] = identity.version.split('.');
  const actualMajorMinor = `${major}.${minor}`;

  if (
    manifest.rubyEngine === identity.engine &&
    manifest.rubyVersionMajorMinor === actualMajorMinor &&
    manifest.rubyPlatform === identity.platform
  ) {
    return { compatible: true };
  }

  const expected = `${manifest.rubyEngine} ${manifest.rubyVersionMajorMinor} (${manifest.rubyPlatform})`;
  const actual = `${identity.engine} ${actualMajorMinor} (${identity.platform})`;

  // Engine is *not* gated here, and 0.2.3 tried it and reverted it.
  //
  // The argument for gating was 024.72's: `compareVersionInfo` calls an
  // engine difference an incompatibility and this function did not, so
  // two deciders disagreed. Making them agree turned one correct red
  // toast into two -- this function's, whose text advises
  // `gem install prism rbs` without having asked, and the handshake's.
  // Neither call site returns, so the client starts either way and the
  // user is told twice, once wrongly.
  //
  // The split is real and is 024.65; what round 38 established is that
  // closing it *here* costs more than it buys, because the disagreement
  // was never visible to a user and the duplicate notification is. The
  // remaining question is which decider owns the *notification*, not
  // which owns the verdict.
  // The payload not applying is not the same fact as OvalLSP not working.
  // What the Core needs is `prism` and `rbs`; the bundled copies are a
  // convenience for the one combination they were built for, and a Ruby
  // carrying its own is the case `SUPPORT_MATRIX` has always described as
  // "may still work". 0.2.1 made that worth distinguishing rather than
  // merely true: the suite is green under Ruby 4.0.6, and telling that
  // user their interpreter is "incompatible" -- in a red toast, on every
  // window -- describes the payload rather than their situation.
  //
  // Asked only when the payload does *not* match, so the ordinary case
  // still spends no process on it.
  if (await probeDependencies(rubyCommand, cwd)) {
    return {
      compatible: true,
      note:
        `This VSIX's bundled native dependencies were built for ${expected} and "${rubyCommand}" is ${actual}, ` +
        'so they are not being used. That Ruby has prism and rbs of its own, which is what the Core needs, ' +
        'so OvalLSP is running against those instead. This combination is not one this release verifies ' +
        '(see docs/SUPPORT_MATRIX.md).'
    };
  }

  return { compatible: false, reason: incompatibilityReason(expected, actual, rubyCommand) };
}

// One caller since 0.2.3 reverted the engine gate that was the second.
// Kept rather than inlined: it is eight lines of user-facing prose with
// two interpolations, and folding that into the middle of a decision
// function makes the decision harder to read for no gain. Round 39
// flagged it as revert residue, which is the right question to ask --
// 0.2.1 left an unreferenced `canonical` wrapper exactly that way. The
// difference is that this one still has a caller.
function incompatibilityReason(expected: string, actual: string, rubyCommand: string): string {
  return (
    `This VSIX's bundled native dependencies were built for ${expected}, but "${rubyCommand}" is ${actual}. ` +
    'These are incompatible.\n\n' +
    'To use OvalLSP, either:\n' +
    '  - install ovallsp\'s own runtime dependencies for this Ruby yourself (gem install prism rbs), or\n' +
    `  - set "ovallsp.rubyExecutablePath" to a ${expected} interpreter matching this VSIX build.\n\n` +
    'See docs/design/adrs/0005-platform-scoped-vsix-with-runtime-compatibility-check.md for details.'
  );
}
