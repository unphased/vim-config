# Image transport spike: encode once, upload once, place many

## Conclusions and rollout decision

**Keep the existing Fast/Paeth PNG encoder and placement-only resizing.** Our
lf/dfdu integrations already use that shared encoder and reuse terminal-resident
pixels for geometry changes. This spike validated those choices, rather than
introducing a new production encoder. No multithreaded encoder or
compression-policy switch is needed.

The intended contract is:

```text
new image/page/version → decode/rasterize → encode PNG once → upload once
same resident content → resize/move/hide/show → placement metadata only
```

Resizing must not repeatedly resample, re-encode, or upload the source pixels.
Scaling/antialiasing quality in the terminal frontend is a separate problem and
is not a reason to reintroduce backend resizing on every geometry change.
New content, eviction, reset or a lost terminal can legitimately need an upload.

What the evidence establishes:

| Layer | Conclusion | Status |
| --- | --- | --- |
| Shared image encoder | Fast/Paeth is a good baseline; keep it | Already the production source default |
| lf | Warm redraw/resize/move reuses uploaded pixels | Real-LF PTY regression tests pass |
| dfdu fork | Geometry changes and hide/show reuse the upload without decoding again | Focused preview tests pass |
| Local Herdr → Ghostty | Text, placement, hide/show and window resize preserve residency | Controlled paired recordings and visual checks pass |
| Herdr tab changes | Leaving a tab frees the host image; returning loads it again | Future bounded cross-tab retention opportunity, not fixed here |
| Remote Herdr → phone | Codec/asset transport on this hop is not established | Not measured; do not assume PNG survives every hop |

These are complementary checks, not a live lf/dfdu-on-iPhone end-to-end test.
Herdr can decode an application's PNG and deliver raw pixels onward: our local
probe used a raw RGBA **file reference**, not inline PNG or raw network traffic.
The codec arriving at a phone cannot be inferred from the application's encoder.

**Rollout boundaries:** no new codec rollout is necessary in this source tree.
Builds from the current shared renderer use Fast/Paeth; installed versions on
other machines were not checked. The separate embedded Hayro PDF backend remains
opt-in and still needs normal lf/dfdu wiring.
Cross-tab retention and remote transport measurements can follow independently;
neither frontend scaling polish nor a new PNG encoder is a prerequisite.

In plain English, **Fast** chooses inexpensive lossless compression. **Paeth**
predicts each pixel byte from neighboring bytes so the remaining differences
compress well. Neither changes the image's pixels or its display quality.

## Measurement scope

**Main metric: new image uploads per user operation, at each boundary.** A faster
encoder cannot recover time/bandwidth spent repeatedly shipping unchanged pixels.
This spike changes no production renderer, Herdr, recorder, or persistent config.

```text
PDF/image → pixels → codec benchmark
                       │
               pre-encoded replay producer
                       │
               term-capture A: app output
                       │
                     Herdr
                       │
               term-capture B: host output
                       │
                    Ghostty
```

Both captures are necessary: an ordinary capture inside a pane cannot measure
Herdr's downstream output. Termplex playback optimization is a separate consumer;
it does not reduce bytes the live application/multiplexer originally emitted.

## Run

Requires Unix/macOS, Rust 1.93+, Python 3, Node, and a sibling termplex checkout (or set
`TERMPLEX_ROOT`). The standalone codec crate uses **experimental native zlib** via
`mtpng`; this dependency is not added to the shared renderer or dfdu.

```sh
make -C spikes/image-transport test
make -s -C spikes/image-transport bench > /tmp/pdf-codecs.csv
make -s -C spikes/image-transport bench INPUT=--noise > /tmp/noise-codecs.csv
make -s -C spikes/image-transport bench INPUT=/path/to/image.png REPEATS=15
# Optional PAGE=2 selects a PDF page, default 1.

# Export a dedicated, stable recording, then audit its raw bytes:
node "$TERMPLEX_ROOT/tools/tcap_output.mjs" /private/test/capture > /tmp/output.raw
make -s -C spikes/image-transport audit RAW=/tmp/output.raw > /tmp/transport.json
```

`audit.mjs` reuses termplex's streaming Kitty parser rather than implementing a
second one. It never opens paths named in recorded file/shared-memory commands.
Its completed-upload sample is capped at 10,000; `transport.coverage.complete`
must be true before treating transport counts as complete. Counts remain relative
to upstream-recognized uploads. Default-action first packets carrying `m` are an
upstream limitation; the adapter explicitly flags them as unsupported and marks
coverage incomplete, as it does for malformed/truncated input. The existing analyzer's raw summary includes
reference-string hashes; use **`transport.direct`** for inline image payloads and
**`transport.references`** for external asset requests.

## Codec results

Apple M1 Max, macOS 27.2.1, Rust 1.100.0, release build. Fifteen steady-state
samples per candidate after an untimed encode/decode validation. Final input runs
were serialized; candidate order is fixed and unrelated desktop activity was not
controlled. CSVs retain wall time, total process CPU time, decoder time, payload
bytes, padded base64 bytes, complete upload bytes, and thread-pool setup cost.

Each cell below is **encode milliseconds / Kitty upload bytes**, not terminal
end-to-end latency. [Full CSVs](results/) also include the other candidates.

| Candidate | PDF vector/text, 1600×800 | JPEG/alpha PDF, 1600² | Incompressible RGB noise, 1600² |
| --- | ---: | ---: | ---: |
| Current PNG Fast/Paeth | 0.91 / 47,572 | 1.83 / 109,724 | 11.25 / 10,265,550 |
| PNG balanced/adaptive | 3.48 / 19,681 | 6.27 / 38,455 | 130.61 / 10,267,899 |
| Raw RGB + fast zlib | 0.99 / 61,014 | 1.99 / 134,833 | 72.71 / 10,822,493 |
| mtpng Fast/Paeth, 4 workers | 2.34 / 45,496 | 4.50 / 88,759 | 57.84 / 10,268,247 |

- **Keep Fast/Paeth as the baseline.** Disabling filtering made these flat PDF
  payloads dramatically larger and was not faster. Raw buffers have almost no
  encoding cost but huge uploads; their near-zero timer result excludes copying,
  base64, I/O, and terminal work.
- **Parallel PNG is real, but this implementation loses to our fast encoder.**
  `mtpng` reduces wall time as workers increase, while consuming much more total
  CPU. This compares different compressor implementations, not just a thread flag.
  Pools are reused and awakened before timing; CSV `pool_setup_ms` is a separate
  one-time cost. Cold one-shot LF behavior can differ from a persistent dfdu worker.
- **Balanced PNG is worth a PDF-specific follow-up.** It saved 59–65% of upload
  bytes on these two PDFs. Our in-process Rust decoder was also faster: about
  0.79/1.44 ms versus 6.79/13.47 ms for Fast/Paeth. This does **not** establish
  Ghostty or Herdr decoder performance. On noise, balanced compression was much
  slower without reducing bytes. No universal compression-policy change is made.

PNG candidates retain the source's RGB/RGBA layout, matching the shared renderer.
PDFs rasterize to opaque RGBA. RGB-only controls run only if every pixel is opaque;
transparent images retain alpha. Every codec is checked by lossless round-trip.
Wire counts match the renderer's `a=t`, 3072-byte payload/4096-character base64
chunks, and omit placement commands. PNG uses `f=100` without redundant `o=z`.
Setup/PDF rasterization, base64 CPU, terminal I/O, GPU completion and actual SSH
transport are not timed. The `decode_ms` raw control is a borrowed-buffer no-op.

## Current residency trace

A disposable background Ghostty instance wrapped an isolated, uniquely named
Herdr **0.9.5** session. Two explicit term-capture recorders observed the inner
producer and outer Herdr client. A separate direct-Ghostty recording was the
control. No user's active pane/server was manipulated. Screenshots and color
checks verified visible image content; the owned session and window were removed.

Input: generated PDF page 1, 1600×800, 35,569 PNG bytes. The producer reads a trusted
pre-encoded `jpg-preview` stream once, so codec cost is absent from this trace.
Its write-completion JSONL events are **not display-completion acknowledgements**.
The producer validates a single reserved-ID direct upload before output. EOF,
`quit`, and SIGTERM clean up its image; tty input is restored before potentially
blocked cleanup output.

Counts below are cumulative; [sanitized measurements](results/residency.json)
contain the phase data. The positive control is deliberately outside the
upload-once scenario.

| Through this phase | App inline uploads | Herdr host asset requests | Host placements |
| --- | ---: | ---: | ---: |
| Initial settled image | 1 | 1 | 3 |
| Ten text redraws | 1 | 1 | 13 |
| Placement resize/move | 1 | 1 | 14 |
| Hide then show | 1 | 1 | 15 |
| Window shrink then restore | 1 | 1 | 17 |
| Switch to another tab and back | 1 | **2** | 19 |
| Deliberately re-upload identical source bytes | **2** | 2 | 22 |

**Good:** text, placement, hide/show and window resizing do not reload pixels.
Identical upstream retransmission also did not add another outer asset request
in this run, though it still wastes producer work and inner transport bytes.

**Concrete target:** tab-away emits uppercase `a=d,d=I`, freeing the host image.
Tab-return issues another upload request for the same host image ID even though
the producer did not upload again. It is not a duplicate *while resident*; it is
an opportunity for bounded **cross-tab retention**. A second tab cycle reproduced
the load and a screenshot confirmed correct content after returning. Review the
[v0.9.5 surface cache/scope lifecycle](https://github.com/herdrdev/herdr/blob/v0.9.5/src/kitty_graphics/surface.rs)
before patching; this spike identifies the boundary, not a complete root-cause fix.

**Important transport distinction:** local Herdr used `f=32,t=f`. The outer stream
contains a filename, not 5.12 MB of base64 pixels. The header describes a 5.12 MB
RGBA asset, but the audit neither reads it nor measures file/GPU loading cost.
Do not interpret this as 5.12 MB of SSH traffic, nor extrapolate local file
transport to remote Herdr. Direct Ghostty received one inline PNG upload through
the same placement/hide/show control and showed the correct pixels.

## Reproduce the residency case safely

1. Build the renderer; generate an inspection PNG as in
   [the PDF spike](../../jpg-preview/PDF-SPIKE.md), then pre-encode it:
   `jpg-preview/target/release/jpg-preview PAGE.png 45 16 0 2 > SOURCE.kitty`.
2. Create a private directory and unique Herdr session name. Use a disposable
   `macwin spawn Ghostty` instance, preserving its cleanup identity. Inspect the
   window before typing. Never attach to or stop the default/user session.
3. Wrap `herdr --session UNIQUE` with `term-capture OUTER_PREFIX`. Use an isolated
   config with `/bin/sh`, non-login shell mode and updates/onboarding disabled.
   Use that same config/session for every subsequent CLI command.
4. Discover the owned pane ID. Run inside it:
   `term-capture INNER_PREFIX python3 emitter.py SOURCE.kitty --events EVENTS.jsonl`.
   The source stream must use image ID **424242**, as the normal CLI does.
5. Wait for the private event log's initial `upload`. Send these lines with
   `herdr --session UNIQUE pane run OWNED_ID 'ACTION'`:
   ten `text` actions; `place 28 9 3 3`; `hide`; `place 28 9 3 3`.
   Take settled screenshots and export the two captures after each phase. Resize
   only the owned window; create/focus only tabs in the owned session, then return.
   Use `reupload` only as the explicit counter-validation control.
6. Send `quit`, stop/delete **UNIQUE**, wait for recorder completion and export
   final streams. Exit the owned Ghostty shell and confirm cleanup with macwin.
   Keep raw captures private; commit only generated-fixture aggregates.

This is a manual GUI probe, not a CI timing assertion. Live exports are checkpoints,
not atomic forensic snapshots; final captures and the source event log corroborate
counts. TIDX timestamps are read-chunk observations, not exact GPU times. Artifacts
for this run are under `/tmp/image-transport-spike/run.H8ISUq/`.

## Recorded-history leverage and next priority

Existing termplex notes (`docs/kitty-playback-performance.md`) already document a
historical downstream capture with 457 uploads for 52 encoded-content identities,
plus substantial PNG→RGBA expansion. That is useful evidence, not proof of current
Herdr behavior or of avoidable residency in every case. We reused those findings;
no months-long archive scan or new history ingestion was needed. For a selected
old capture, use termplex's existing finalized-frame analyzer with an explicit
frame range; do not rewrite/deduplicate authoritative recordings in place.

Prioritize: (1) preserve bounded terminal residency across tabs, with hide versus
free semantics and correct content/version/page identity; (2) measure the actual
remote Herdr asset path; (3) compare PDF-specific compression under representative
bandwidth/receiver decoders. New content, terminal loss/reconnect, eviction and
reset can legitimately need a cold upload. Never suppress them merely because a
hash appeared earlier in a recording.

Validation: 8 audit tests, 7 producer tests and 6 codec tests; codec fmt/Clippy;
22 lf tests including both real-LF PTY smoke cases; and 17 focused dfdu preview
tests (unchanged-frame, geometry-only placement, hide/show and stale-work cases).
The latter validate the existing frontend contracts, not a live dfdu-in-Herdr run.
