import * as assert from 'assert';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { chooseServerRuby, installedRubies, queryGemPaths, ServerRubyProbes } from '../../serverRuby';

describe('installedRubies', () => {
  const directories: Record<string, string[]> = {
    '/h/.rbenv/versions': ['3.2.6', '3.4.7', '3.4.10', 'jruby-9.4.0'],
    '/h/.rubies': ['ruby-3.4.8', '3.14.1']
  };
  const list = (directory: string) => directories[directory.split(path.sep).join('/')] ?? [];

  it('lists the ones of the version, newest first, whichever manager has them', () => {
    assert.deepStrictEqual(installedRubies('3.4', { home: '/h', platform: 'linux', list }), [
      path.join('/h/.rbenv/versions/3.4.10/bin/ruby'),
      path.join('/h/.rubies/ruby-3.4.8/bin/ruby'),
      path.join('/h/.rbenv/versions/3.4.7/bin/ruby')
    ]);
  });

  it("adds Homebrew's on macOS, where nothing else may be installed", () => {
    assert.deepStrictEqual(installedRubies('3.4', { home: undefined, platform: 'darwin', list }), [
      path.join('/opt/homebrew/opt/ruby@3.4/bin/ruby'),
      path.join('/opt/homebrew/opt/ruby/bin/ruby')
    ]);
  });
});

describe('chooseServerRuby', () => {
  let extensionRoot: string;

  beforeEach(() => {
    extensionRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'ovallsp-server-ruby-'));
    fs.mkdirSync(path.join(extensionRoot, 'core'));
    fs.writeFileSync(
      path.join(extensionRoot, 'core', 'PLATFORM_MANIFEST.json'),
      JSON.stringify({ rubyEngine: 'ruby', rubyVersionMajorMinor: '3.4', rubyPlatform: 'arm64-darwin25' })
    );
  });

  afterEach(() => {
    fs.rmSync(extensionRoot, { recursive: true, force: true });
  });

  function choose(working: string[], explicit = false) {
    const probes: ServerRubyProbes = {
      check: async (ruby) =>
        working.includes(ruby) ? { compatible: true } : { compatible: false, reason: `${ruby} is too old` },
      candidates: (version) => (version === '3.4' ? ['/rubies/broken', '/rubies/3.4.10'] : []),
      gemPaths: async (ruby) => [`/gems/of/${ruby}`]
    };
    return chooseServerRuby(
      { extensionRoot, projectRuby: 'shim', explicit, cwd: extensionRoot, home: undefined },
      probes
    );
  }

  it("runs the server on the project's Ruby when that can", async () => {
    assert.deepStrictEqual(await choose(['shim', '/rubies/3.4.10']), {
      command: 'shim',
      compatibility: { compatible: true }
    });
  });

  it("runs it on another installed Ruby otherwise, and reads the project's gems", async () => {
    const chosen = await choose(['/rubies/3.4.10']);

    assert.strictEqual(chosen.command, '/rubies/3.4.10');
    assert.deepStrictEqual(chosen.gemPaths, ['/gems/of/shim']);
    assert.match(chosen.note ?? '', /3\.4\.10.*\/gems\/of\/shim/);
  });

  it('does not go past the one the user named', async () => {
    const chosen = await choose(['/rubies/3.4.10'], true);

    assert.strictEqual(chosen.command, 'shim');
    assert.strictEqual(chosen.compatibility.compatible, false);
  });

  it("says what is wrong with the project's Ruby when there is no other", async () => {
    assert.deepStrictEqual(await choose([]), {
      command: 'shim',
      compatibility: { compatible: false, reason: 'shim is too old' }
    });
  });
});

describe('queryGemPaths', () => {
  it('answers the directories a Ruby keeps its gems in', async function () {
    this.timeout(10_000);
    const paths = await queryGemPaths('ruby');

    assert.ok(paths.length > 0);
    assert.ok(paths.every((found) => path.isAbsolute(found)));
  });

  it('answers none for a command that does not run', async () => {
    assert.deepStrictEqual(await queryGemPaths('/no/such/ruby'), []);
  });
});
