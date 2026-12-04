import { createReadStream } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const DEFAULT_TERMPLEX_ROOT = fileURLToPath(new URL('../../../termplex/', import.meta.url));
const DEFAULT_MAX_INTERVALS = 10_000;

async function loadAnalyzer(root) {
  const path = resolve(root, 'tools/analyze_kitty_stream.mjs');
  try {
    const api = await import(pathToFileURL(path));
    if (typeof api.KittyStreamAnalyzer !== 'function' || typeof api.KittyApcScanner !== 'function') {
      throw new Error('missing KittyStreamAnalyzer or KittyApcScanner export');
    }
    return api;
  } catch (error) {
    throw new Error(`Cannot import termplex analyzer at ${path}: ${error.message}\nSet TERMPLEX_ROOT or pass --termplex ROOT pointing to a termplex checkout with tools/analyze_kitty_stream.mjs.`, { cause: error });
  }
}

/** Audit a sync or async iterable of raw terminal byte chunks. */
export async function analyze(chunks, {
  termplexRoot = process.env.TERMPLEX_ROOT || DEFAULT_TERMPLEX_ROOT,
  maxIntervals = DEFAULT_MAX_INTERVALS,
} = {}) {
  const { KittyStreamAnalyzer, KittyApcScanner } = await loadAnalyzer(termplexRoot);
  const analyzer = new KittyStreamAnalyzer({ includeIntervals: true, maxIntervals });
  const headers = new Map();
  let headersTruncated = false;
  let unsupportedDefaultActionPackets = 0;
  // Keep the first maxIntervals starting headers. The upstream interval sample
  // favors large payloads, so a retained interval can lack a retained header.
  const scanner = new KittyApcScanner({ onCommandStart({ fields, start }) {
    const action = fields.get('a') ?? 't';
    // Upstream assumes an m field without a is a continuation, even when
    // format/dimension keys identify a valid default-action first packet.
    if (!fields.has('a') && fields.has('m')
        && ['f', 's', 'v', 't', 'o'].some(key => fields.has(key))) {
      unsupportedDefaultActionPackets++;
    }
    if ((action !== 't' && action !== 'T') || (!fields.has('a') && fields.has('m'))) return;
    if (headers.size >= maxIntervals) {
      headersTruncated = true;
      return;
    }
    headers.set(start, { imageId: fields.get('i') ?? null, transport: fields.get('t') ?? 'd' });
  } });
  for await (const chunk of chunks) {
    scanner.consume(chunk);
    analyzer.consume(chunk);
  }
  scanner.finish();
  const { uploadIntervals, ...upstream } = analyzer.finish();

  const direct = { uploads: 0, encodedPayloadBytes: 0, base64WireBytes: 0, uniqueContents: 0,
    repeatedUploads: 0, repeatedEncodedPayloadBytes: 0, repeatedBase64WireBytes: 0 };
  const references = Object.fromEntries(['f', 't', 's'].map(key => [key, { uploads: 0, referenceBytes: 0, base64WireBytes: 0 }]));
  const unknown = { uploads: 0, decodedPayloadBytes: 0, base64WireBytes: 0 };
  const seen = new Set();
  let classifiedUploads = 0;
  const items = uploadIntervals.items.map(interval => {
    const { start, end, payloadBytes, payloadWireBytes, contentHash, format, compression, rawWidth, rawHeight } = interval;
    const header = headers.get(start);
    const base = { start, end, imageId: header?.imageId ?? null, transport: header?.transport ?? null, base64WireBytes: payloadWireBytes };
    if (!header) return { ...base, kind: 'unclassified', decodedPayloadBytes: payloadBytes };
    classifiedUploads++;
    if (header.transport === 'd') {
      direct.uploads++;
      direct.encodedPayloadBytes += payloadBytes;
      direct.base64WireBytes += payloadWireBytes;
      const identity = JSON.stringify([format, compression, rawWidth, rawHeight, contentHash]);
      const repeated = seen.has(identity);
      if (repeated) {
        direct.repeatedUploads++;
        direct.repeatedEncodedPayloadBytes += payloadBytes;
        direct.repeatedBase64WireBytes += payloadWireBytes;
      } else {
        seen.add(identity);
      }
      return { ...base, kind: 'direct', encodedPayloadBytes: payloadBytes, contentHash, format, compression, rawWidth, rawHeight, repeated };
    }
    if (Object.hasOwn(references, header.transport)) {
      const ref = references[header.transport];
      ref.uploads++;
      ref.referenceBytes += payloadBytes;
      ref.base64WireBytes += payloadWireBytes;
      return { ...base, kind: 'reference', referenceBytes: payloadBytes };
    }
    unknown.uploads++;
    unknown.decodedPayloadBytes += payloadBytes;
    unknown.base64WireBytes += payloadWireBytes;
    return { ...base, kind: 'unknown', decodedPayloadBytes: payloadBytes };
  });
  direct.uniqueContents = seen.size;
  const { summary } = upstream;
  const completedUploads = summary.uploads.logical;
  const parseClean = summary.commands.malformed === 0 && summary.commands.incomplete === 0
    && summary.uploads.malformed === 0 && summary.uploads.incomplete === 0;
  return {
    schema: 'image-transport-audit/v1',
    analyzer: upstream,
    transport: {
      placements: summary.placements, deletes: summary.deletes,
      direct, references, unknown,
      coverage: {
        complete: classifiedUploads === completedUploads && parseClean && unsupportedDefaultActionPackets === 0,
        recognizedUploadsComplete: classifiedUploads === completedUploads,
        parseClean, unsupportedDefaultActionPackets,
        completedUploads, classifiedUploads, unclassifiedUploads: completedUploads - classifiedUploads,
        headerLimit: maxIntervals, headersTruncated,
      },
    },
    uploadIntervals: { ...uploadIntervals, items },
    caveats: [
      'analyzer is the upstream raw-stream report: its content hashes, byte totals and repeat rankings mix direct data and external reference strings. Use transport.direct for image payload accounting.',
      'Only syntactically completed uploads recognized by the upstream analyzer are classified; this does not validate or decode an image, confirm delivery or observe terminal replies. See analyzer.summary for malformed and incomplete counts.',
      'Encoded payload bytes are measured after base64 decoding, before any image decoding or decompression; base64 wire bytes exclude the APC envelope.',
      'External f (file), t (temporary file), and s (shared memory) measurements are reference-string bytes only. No recorded target is opened, and its pixels and size are unknown.',
      'Repeated direct payload means the same encoded bytes, format, compression and dimensions, independent of image ID. This does not prove redundant terminal residency (e.g. across a deletion or reconnect).',
      'coverage counts are relative to uploads recognized by the upstream parser. It does not support a default-action first packet carrying m; these are explicitly flagged and make coverage.complete false. Malformed/incomplete input also makes coverage incomplete.',
      'If coverage.complete is false, transport upload totals describe only recognized/matched uploads and are lower bounds, not capture totals. Upstream retains the largest intervals; header retention favors earliest starts. Placement and delete counts are not sampled.',
    ],
  };
}

const usage = 'Usage: node audit.mjs RAW_OUTPUT [--termplex ROOT] [--max-intervals N]\nExport RAW_OUTPUT with: node TERMPLEX/tools/tcap_output.mjs PREFIX > output.raw';

async function main([raw, ...args]) {
  if (!raw || raw.startsWith('--')) throw new Error(usage);
  const options = {};
  for (let i = 0; i < args.length; i += 2) {
    const [flag, value] = [args[i], args[i + 1]];
    if (!value || value.startsWith('--')) throw new Error(usage);
    if (flag === '--termplex') options.termplexRoot = value;
    else if (flag === '--max-intervals') options.maxIntervals = Number(value);
    else throw new Error(usage);
  }
  async function* rawChunks() { yield* createReadStream(raw); }
  process.stdout.write(`${JSON.stringify(await analyze(rawChunks(), options))}\n`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main(process.argv.slice(2)).catch(error => {
    console.error(`capture audit failed: ${error.message}`);
    process.exitCode = 1;
  });
}
