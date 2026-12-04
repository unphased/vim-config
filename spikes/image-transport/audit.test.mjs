import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { analyze } from './audit.mjs';

const apc = (header, body = '') => Buffer.from(`\x1b_G${header};${body}\x1b\\`);
const b64 = (value) => Buffer.from(value).toString('base64');
const upload = (header, value) => apc(header, b64(value));
const rgb = Buffer.from([1, 2, 3]);

// Uses the real termplex analyzer; if absent, analyze() explains how to set TERMPLEX_ROOT.
test('one upload followed by placement commands, plus transmit-and-place and deletes', async () => {
  const report = await analyze([
    upload('i=7,f=24,s=1,v=1', rgb),
    ...Array.from({ length: 25 }, () => apc('a=p,i=7')),
    upload('a=T,t=d,i=8,f=24,s=1,v=1', rgb),
    apc('a=d,d=i,i=7'),
  ]);
  assert.equal(report.transport.direct.uploads, 2);
  assert.equal(report.transport.direct.encodedPayloadBytes, 6);
  assert.equal(report.transport.direct.base64WireBytes, 8);
  assert.equal(report.transport.placements, 26);
  assert.equal(report.transport.deletes, 1);
  assert.deepEqual(report.uploadIntervals.items.map(({ imageId, transport }) => [imageId, transport]), [['7', 'd'], ['8', 'd']]);
});

test('counts exact repeats across IDs and deletions without inferring residency', async () => {
  // An 8×8 PNG padded with a tEXt chunk to exactly 192 bytes, also the
  // size of an 8×8 RGB raster. The identities differ by format alone.
  const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAADElEQVR4nGNgGB4AAADIAAGtQHYiAAAAb3RFWHRDb21tZW50AHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHjRwcafAAAAAElFTkSuQmCC', 'base64');
  assert.equal(png.length, 8 * 8 * 3);
  const report = await analyze([
    upload('a=t,f=100,i=1', png), apc('a=d,d=I,i=1'),
    upload('a=t,f=100,i=2', png),
    upload('a=t,f=24,s=8,v=8,i=3', png),
  ]);
  const { direct } = report.transport;
  assert.equal(direct.uploads, 3);
  assert.equal(direct.uniqueContents, 2);
  assert.equal(direct.repeatedUploads, 1);
  assert.equal(direct.repeatedEncodedPayloadBytes, png.length);
  assert.equal(direct.repeatedBase64WireBytes, b64(png).length);
  assert.deepEqual(report.uploadIntervals.items.map(({ rawWidth, rawHeight }) => [rawWidth, rawHeight]), [[8, 8], [8, 8], [8, 8]]);
  assert.match(report.caveats.join(' '), /not prove.*redundan/i);
});

test('matches a multipart interval to its first header across arbitrary stream chunks', async () => {
  const pixels = Buffer.alloc(3072 + 3, 0x8a);
  const output = Buffer.concat([
    Buffer.from('ordinary terminal text'),
    upload('a=t,m=1,i=12,f=24,s=1025,v=1', pixels.subarray(0, 3072)),
    upload('m=0', pixels.subarray(3072)),
  ]);
  async function* chunks() {
    for (let i = 0; i < output.length;) {
      const next = i + i % 7 + 1;
      yield output.subarray(i, next);
      i = next;
    }
  }
  const report = await analyze(chunks());
  assert.equal(report.transport.direct.uploads, 1);
  assert.equal(report.transport.direct.encodedPayloadBytes, pixels.length);
  assert.equal(report.transport.direct.base64WireBytes, 4096 + 4);
  const [interval] = report.uploadIntervals.items;
  assert.equal(interval.start, 22);
  assert.equal(interval.end, output.length);
  assert.equal(interval.imageId, '12');
  assert.equal(interval.transport, 'd');
  assert.equal(interval.rawWidth, 1025);
});

test('counts external references separately; never inspects their targets or reports reference hashes as pixel hashes', async () => {
  // Same three bytes used as both a name and an RGB pixel; also a nonexistent path.
  const name = '../';
  const nonexistent = '/not-a-real-directory/image.png';
  const report = await analyze([
    upload('a=t,t=f,f=24,s=1,v=1,i=1', name),
    upload('a=t,t=t,f=24,s=1,v=1,i=2', name),
    upload('a=t,t=s,f=100,i=3', nonexistent),
    upload('a=t,t=d,f=24,s=1,v=1,i=4', name),
    upload('a=t,t=x,i=5', name),
  ]);
  assert.equal(report.transport.direct.uploads, 1);
  assert.equal(report.transport.direct.encodedPayloadBytes, 3);
  assert.equal(report.transport.direct.repeatedUploads, 0);
  assert.deepEqual(report.transport.references, {
    f: { uploads: 1, referenceBytes: 3, base64WireBytes: 4 },
    t: { uploads: 1, referenceBytes: 3, base64WireBytes: 4 },
    s: { uploads: 1, referenceBytes: nonexistent.length, base64WireBytes: b64(nonexistent).length },
  });
  assert.deepEqual(report.transport.unknown, { uploads: 1, decodedPayloadBytes: 3, base64WireBytes: 4 });
  assert.equal(report.analyzer.summary.uploads.repeatedLogical, 2); // Unsafe to interpret as pixel repeats.
  for (const interval of report.uploadIntervals.items.filter(({ transport }) => transport !== 'd')) {
    assert.ok(!('contentHash' in interval));
  }
  assert.ok(!JSON.stringify(report).includes(nonexistent));
});

test('flags valid default-action first packets carrying m as unsupported, not complete zero-upload captures', async () => {
  for (const chunks of [
    [upload('f=24,s=1,v=1,i=12,m=1', rgb), apc('m=0')],
    [upload('f=24,s=1,v=1,i=12,m=0', rgb)],
  ]) {
    const report = await analyze(chunks);
    assert.equal(report.transport.coverage.complete, false);
    assert.equal(report.transport.coverage.unsupportedDefaultActionPackets, 1);
  }
});

test('exposes malformed and incomplete transfers separately from completed ones', async () => {
  const report = await analyze([
    apc('a=t,i=1', '!bad'),
    apc('m=0,i=2', 'AAAA'),
    upload('a=t,i=3,m=1,f=24,s=2,v=1', rgb),
    Buffer.from('\x1b_Ga=t,i=4,t=f;YWJj'), // No ST terminator.
  ]);
  assert.equal(report.analyzer.summary.uploads.malformed, 2);
  assert.equal(report.analyzer.summary.uploads.incomplete, 2);
  assert.equal(report.analyzer.summary.commands.incomplete, 1);
  assert.equal(report.transport.direct.uploads, 0);
  assert.equal(report.transport.references.f.uploads, 0);
  assert.equal(report.transport.coverage.complete, false);
  assert.equal(report.transport.coverage.parseClean, false);
});

test('reports partial transport coverage when the bounded interval/header budget is exceeded', async () => {
  const report = await analyze([
    upload('a=t,i=1,f=24,s=1,v=1', rgb),
    upload('a=t,i=2,f=24,s=2,v=1', Buffer.alloc(6)),
  ], { maxIntervals: 1 });
  assert.equal(report.uploadIntervals.truncated, true);
  assert.equal(report.uploadIntervals.items.length, 1);
  assert.equal(report.uploadIntervals.items[0].kind, 'unclassified');
  assert.equal(report.transport.coverage.complete, false);
  assert.equal(report.transport.coverage.headersTruncated, true);
  assert.equal(report.transport.coverage.completedUploads, 2);
  assert.equal(report.transport.coverage.unclassifiedUploads, 2);
  assert.equal(report.transport.direct.uploads, 0);
});

test('CLI streams a raw output file and explains a missing termplex checkout', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'capture-audit-'));
  try {
    const raw = join(dir, 'output.raw');
    await writeFile(raw, upload('a=t,i=1,f=24,s=1,v=1', rgb));
    const script = fileURLToPath(new URL('./audit.mjs', import.meta.url));
    const run = spawnSync(process.execPath, [script, raw], { encoding: 'utf8', cwd: dir });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(JSON.parse(run.stdout).transport.direct.uploads, 1);
    const bad = spawnSync(process.execPath, [script, raw, '--termplex', join(dir, 'missing')], { encoding: 'utf8' });
    assert.equal(bad.status, 1);
    assert.match(bad.stderr, /TERMPLEX_ROOT/);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
