import * as assert from 'assert';
import * as fs from 'fs';
import * as path from 'path';

describe('diagnostic settings public contract', () => {
  const manifest = JSON.parse(fs.readFileSync(path.resolve(__dirname, '../../../package.json'), 'utf8'));
  const settings = manifest.contributes.configuration.properties;
  const schema = settings['ovallsp.diagnostics.severities'];
  const checks = schema.properties as Record<string, { type: string; enum: string[]; default: string }>;

  // The server's own list, so that a check added there is offered here.
  const configuration = fs.readFileSync(
    path.resolve(__dirname, '../../../../core/lib/ovallsp/diagnostics/configuration.rb'), 'utf8');
  const served = new Map(
    [...configuration.split('DEFAULT_SEVERITIES = {')[1].split('}')[0].matchAll(/^ {8}"([a-z-]+)" => :(\w+)/gm)].map((match) => [match[1], match[2]]));

  it('offers every check the server has, with the default the server gives it', () => {
    assert.strictEqual(settings['ovallsp.diagnostics.mode'], undefined);
    assert.strictEqual(schema.additionalProperties, false);
    assert.ok(served.size > 5);
    assert.deepStrictEqual(new Map(Object.entries(checks).map(([code, check]) => [code, check.default])), served);
  });

  it('lets each check be reported as anything, or not at all', () => {
    assert.deepStrictEqual(schema.default, {});
    assert.strictEqual(schema.type, 'object');
    assert.strictEqual(schema.scope, 'resource');
    for (const check of Object.values(checks)) {
      assert.strictEqual(check.type, 'string');
      assert.deepStrictEqual(check.enum, ['error', 'warning', 'information', 'hint', 'none']);
    }
  });
});
