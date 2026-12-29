import * as fs from 'fs';
import * as path from 'path';
import { execFile } from 'child_process';
import { bundledRubyVersion, checkBundledCoreCompatibility, CompatibilityResult, spawnCwd } from './platformCompatibility';

// Which Ruby runs the server, which need not be the one the project runs
// on: a project on an older Ruby is read just as well by a newer one, as
// long as the server is told where the project's own gems are.

export interface ServerRuby {
  command: string;
  compatibility: CompatibilityResult;
  /** Where the project's Ruby keeps its gems, when another runs the server. */
  gemPaths?: string[];
  /** For the output channel, when another Ruby than the project's was picked. */
  note?: string;
}

export interface InstalledRubiesEnv {
  home: string | undefined;
  platform: NodeJS.Platform;
  /** The names in a directory, or none where it cannot be read. */
  list: (directory: string) => string[];
}

function childrenOf(directory: string): string[] {
  try {
    return fs.readdirSync(directory);
  } catch {
    return [];
  }
}

/** The Rubies of `version` ("3.4") that version managers and Homebrew installed, newest first. */
export function installedRubies(version: string, env: InstalledRubiesEnv): string[] {
  const home = env.home;
  const managed = home
    ? [
        path.join(home, '.local', 'share', 'mise', 'installs', 'ruby'),
        path.join(home, '.asdf', 'installs', 'ruby'),
        path.join(home, '.rbenv', 'versions'),
        path.join(home, '.rubies')
      ]
    : [];
  const matching = managed.flatMap((directory) =>
    env
      .list(directory)
      .map((name) => ({ name, patch: patchOf(name, version) }))
      .filter((found) => found.patch !== undefined)
      .map((found) => ({ patch: found.patch as number, directory: path.join(directory, found.name) }))
  );
  matching.sort((a, b) => b.patch - a.patch);

  const homebrew =
    env.platform === 'darwin' ? [`/opt/homebrew/opt/ruby@${version}`, '/opt/homebrew/opt/ruby'] : [];
  const executable = env.platform === 'win32' ? 'ruby.exe' : 'ruby';
  return [...matching.map((found) => found.directory), ...homebrew].map((directory) =>
    path.join(directory, 'bin', executable)
  );
}

/** `7` for "3.4.7" or "ruby-3.4.7" when `version` is "3.4". */
function patchOf(name: string, version: string): number | undefined {
  const match = /^(?:ruby-)?(\d+\.\d+)\.(\d+)$/.exec(name);
  return match && match[1] === version ? Number(match[2]) : undefined;
}

export function queryGemPaths(rubyCommand: string, cwd?: string): Promise<string[]> {
  return new Promise((resolve) => {
    execFile(
      rubyCommand,
      ['-e', 'print Gem.path.join("\\n")'],
      { timeout: 5000, cwd: spawnCwd(rubyCommand, cwd) },
      (err, stdout) => resolve(err ? [] : stdout.split('\n').filter((line) => path.isAbsolute(line)))
    );
  });
}

export interface ServerRubyInput {
  extensionRoot: string;
  /** What the project resolves to. */
  projectRuby: string;
  /** Whether the user named it, which is then the only one that will do. */
  explicit: boolean;
  cwd: string;
  home: string | undefined;
}

export interface ServerRubyProbes {
  check: (rubyCommand: string) => Promise<CompatibilityResult>;
  candidates: (version: string) => string[];
  gemPaths: (rubyCommand: string) => Promise<string[]>;
}

export async function chooseServerRuby(
  input: ServerRubyInput,
  probes: ServerRubyProbes = {
    check: (ruby) => checkBundledCoreCompatibility(input.extensionRoot, ruby, undefined, input.cwd),
    candidates: (version) =>
      installedRubies(version, { home: input.home, platform: process.platform, list: childrenOf }).filter((ruby) =>
        fs.existsSync(ruby)
      ),
    gemPaths: (ruby) => queryGemPaths(ruby, input.cwd)
  }
): Promise<ServerRuby> {
  const compatibility = await probes.check(input.projectRuby);
  const version = bundledRubyVersion(input.extensionRoot);
  if (compatibility.compatible || input.explicit || !version) {
    return { command: input.projectRuby, compatibility };
  }

  for (const candidate of probes.candidates(version)) {
    const found = await probes.check(candidate);
    if (found.compatible) {
      const gemPaths = await probes.gemPaths(input.projectRuby);
      return {
        command: candidate,
        compatibility: found,
        gemPaths,
        note:
          `OvalLSP: running the server on ${candidate}, because the project's own Ruby cannot run it. ` +
          `The project's gems are read from ${gemPaths.length > 0 ? gemPaths.join(', ') : 'that Ruby instead'}.`
      };
    }
  }
  return { command: input.projectRuby, compatibility };
}
