# Rust image preview dogfood

Pure-Rust JPEG, PNG, and Sony ARW previews: orientation, full-resolution PNG
upload, and Kitty placement metadata to fit the preview area. No kitten, Perl, Unicode
placeholders, terminal-response queries, temporary JPEGs, persistent image cache,
or background preloading on lf's image path. The executable keeps its original
`jpg-preview` name for compatibility.

**Production policy:** encode lossless PNG with **Fast compression + Paeth
prediction**, upload once for the current content/version, then let the terminal
resize/reposition resident pixels with placement commands. Geometry-only changes
in our lf/dfdu integrations must not trigger image resampling, PNG encoding or
pixel retransmission. Frontend scaling quality is independent of this policy.
The [transport spike conclusions](../spikes/image-transport/README.md#conclusions-and-rollout-decision)
explain what is already implemented and what remains unmeasured beyond Herdr.

```sh
make -C ~/.vim/jpg-preview
~/.vim/jpg-preview/target/release/jpg-preview photo.ARW 40 20 60 1
```

Arguments are `[--lf-id ID] IMAGE WIDTH HEIGHT X Y`, with dimensions/position in
terminal cells. Standalone output is a Kitty graphics stream on stdout.
`bat-lf-previewer` supplies lf's client ID and selects this binary for JPEG, PNG,
and case-insensitive `.arw` paths. Other image formats report unsupported rather
than implicitly falling back to legacy tools.

PDF previews are wired in `bat-lf-previewer`, not the Rust binary. Install Poppler
(`brew install poppler` / `apt install poppler-utils`); no Rust rebuild is needed.
The shell renders only page 1 with `pdftoppm -f 1 -singlefile -scale-to 1600 -png`
and feeds that PNG to the same renderer. PNGs are cached under
`~/.cache/lf-previewer/pdf/`, keyed by source path, size, mtime, and ctime, so
revisiting an unchanged PDF skips conversion. These disposable previews can be
deleted to reclaim space. Preloading skips PDFs, and conversion failures are not
cached. The Rust timing row excludes PDF conversion.

An opt-in [embedded Hayro PDF spike](PDF-SPIKE.md) tests page-selectable rendering
in the shared library without Poppler. Run `make -C jpg-preview test-pdf-spike`
from the repository root. It is not yet enabled in lf or dfdu.

Build on each machine running lf (Rust 1.93+). The binary can also be installed
as `jpg-preview` on PATH. Root `make all` builds it; `make test` runs its tests.
With lf installed and the release binary built, run the isolated real-LF PTY
smoke test with `LF_REAL_SMOKE=1 python3 ~/.vim/test-lf-previewer.py`. It checks
original 512×512 pixels with 256×256 placement, metadata-only redraw/resize/move,
selection/file-version invalidation, acknowledgement, quit, and resource cleanup;
this fast-sink check does not replace visual Ghostty tests.

- **JPEG:** pure-Rust decoding and EXIF orientation, lossless PNG protocol output.
- **PNG:** pure-Rust decoding; alpha preserved.
  Grayscale and 16-bit input are converted to 8-bit RGB/RGBA inside the PNG.
- **Sony ARW:** seek to classic TIFF IFD0 tags `0x0201`/`0x0202` and read only the
  embedded JPEG. Valid outer TIFF orientation overrides embedded JPEG orientation
  once. Missing/unsupported preview layouts fail explicitly; no full-RAW decode.

Cell pixel dimensions use the controlling tty's `TIOCGWINSZ` values, falling back
to 10×20 pixels when unavailable. `LF_IMAGE_CELL_PIXELS=10x20` overrides this for
repeatable headless benchmarks. Rust uploads original oriented pixels once;
Kitty's placement fits the image to the available area, preserving aspect ratio
without upscaling: only the limiting `c` or `r` axis is specified (neither for
native-sized small images). Geometry changes send placement metadata only.
Decoded images above 64 million pixels and encoded input above 128 MiB are
rejected. The encoded bound applies to the embedded JPEG, not the entire ARW;
large RAW pixel data is neither scanned nor loaded. Reads are bounded before
decoder construction. Image ID remains 424242 so the existing lf cleaner works.

## Library

**Do not call `render` for every resize/redraw.** It is a full-upload convenience
function and encodes a fresh pixel-upload stream on each call. A persistent
frontend should call `upload_image` for new content, retain the image ID, and use
`place_image` for geometry changes. Our dfdu integration follows that split; the lf CLI uses
resident receipts to reuse the upload across helper invocations.

The `jpg_preview` Rust library exposes `is_supported_image(path)` for
case-insensitive extension detection (not content validation), and
`render(path, cells_w, cells_h, x, y, image_id)` to return a complete Kitty
stream as `Vec<u8>`. Bounds and zero-based coordinates are terminal cells;
Both `render` and `place_image` use the caller's explicit `c`/`r` rectangle;
the caller must supply an aspect-fitting rectangle. Only the CLI computes
single-axis placement to preserve aspect ratio.
Like the CLI, the library transmits original-resolution pixels, but performs no
terminal I/O or cell-size detection. `upload_image(path, image_id)` returns the
upload stream and oriented dimensions; `place_image(cells_w, cells_h, x, y, image_id)`
returns metadata only. The caller supplies a nonzero image ID;
`hide_image(image_id)` removes placements while retaining pixels, whereas
`delete_image(image_id)` frees the image and all its placements. Errors include invalid input, zero bounds or ID, and
coordinate overflow. Reusing an ID replaces that terminal image.

## Production: upload once, place repeatedly

```text
first content → decode/orient → full-resolution PNG → LF upload (a=t) + placement (a=p)
same content → geometry/visibility change → LF placement (a=p), no pixel payload
```

LF and standalone previews now use original oriented resolution. Larger first
transfers are intentional: terminal-resident pixels permit later placement changes
without resizing, re-encoding, or retransmission. Only one image is retained per
LF client, not a multi-image cache. Standalone invocations upload once each and
persist no receipts. The first LF row remains reserved for timings. PNG input is
still decoded and re-encoded; it is not a pass-through optimization.

Earlier full-resolution experiments were rolled back because ordinary phone JPEGs
produced streams around 20 MB and delays exceeding one second. The current choice
explicitly accepts that initial cost in exchange for resident reuse. Historical
fit-sized benchmarks below quantify that tradeoff, not today's upload dimensions.

## Live lf timings

Normal lf previews reserve the first preview row for one stdout diagnostic line;
image sizing uses the remaining height and placement starts one row lower. For
example (all stage values are rounded milliseconds):

```text
total=85ms lf-wait=42 compress=11 read=10 decode=10 resize=6 protocol=2 file=1 notify=0 orientation=0 782KiB>4.9MiB 1338x1784
```

- `total`: elapsed Rust invocation time, including acknowledged delivery.
- `file`: private command-file/FIFO setup and writing the prepared stream.
- `notify`: send the small source request and wait for server forwarding.
- `lf-wait`: remaining time until LF executes the image write and acknowledges it;
  includes scheduling, source parsing, tty backpressure, and starting the ack shell.
  LF work can begin during `notify`; this is not an isolated LF CPU measurement.
- `decode`: image decoding, including orientation metadata lookup.
- `read`: file read / ARW JPEG extraction, format detection, decoder construction.
- `orientation`: applying orientation; `resize`: RGB/RGBA8 color conversion
  (the current CLI does not resample pixels to the preview bounds).
- `compress`: lossless PNG Fast/Paeth encoding; `protocol`: base64/Kitty assembly.
- `782KiB>4.9MiB`: encoded input bytes → actual Kitty-stream bytes. For ARW,
  input size is the embedded JPEG, not the RAW file.
- Final dimensions: original oriented image pixels. Stages are sorted by descending cost
  after total, so narrow panes show the largest bottlenecks before clipping.

The row is finalized after lf acknowledges its writes, since delivery cannot be
measured in advance. lf publishes preview stdout after the helper exits; text
therefore appears above, without repainting over the image. `lf-wait` is **not** a
Ghostty display acknowledgement: SSH/terminal buffering and final rendering can
continue afterward. Total excludes the shell's MIME detection/startup and lf's
later stdout publication. Stage sums can differ slightly from total due to
rounding and other overhead. A one-row pane reports insufficient image space.
Standalone and `lf -single` keep their previous raw-output behavior.

Photo JPEGs can still expand when converted to lossless PNG and base64;
flat-color screenshots compress much better. The wire byte count helps
distinguish this cost from decoding rather than inferring from file size.

## Herdr / SSH flicker

The acknowledgement shell can make LF invoke the previewer twice for one
selection. The second same-ID upload exposed an empty intermediate image state
in Herdr. The renderer now skips that redundant work using a **display receipt**:

```text
request → matching display identity + geometry? → reused status only
        └─ no → matching resident identity? → placement-only LF write + ACK
                  └─ no → full-resolution upload + placement + ACK
cleaner → forget display receipt → hide placements (d=i), retain pixels
quit → forget both receipts → free image (d=I)
```

Two private metadata/status files per LF client, each at most 2 KiB, live under
`<lf-runtime>/jpg-preview-receipts/`: `ID.resident` identifies terminal pixels and
`ID.receipt` additionally identifies displayed geometry. They store **no pixels or
encoded image**. Both keys include LF process birth identity (plus Linux boot ID),
source path/file version, and renderer executable identity; only the display key
includes geometry/cell size. A miss or unavailable identity conservatively uploads.
Receipts are atomically published after successful delivery and a file-version
recheck; unsafe, oversized, symlink, and FIFO receipts are rejected.

The cleaner hides placements but retains the single resident image: redraws,
resizes, moves, and image→text→same-image transitions send placement metadata only.
Selecting another image or modifying the file replaces resident pixels. The quit
hook frees pixels and forgets both receipts without requiring a live LF socket for
metadata cleanup. Restart running LF instances to load the hook. Standalone and
`lf -single` remain stateless. Abrupt termination can leave small metadata files,
but old process/boot identity cannot suppress another session's first preview.

Overlapping helpers and cleaners serialize receipt lookup, terminal mutation, and
publication with a per-LF advisory lock. Private zero-byte `ID.lock` files remain
under `<lf-runtime>/jpg-preview-locks/` after quit; they contain no image/status
metadata and are deliberately not unlinked while another helper might be queued
on the same inode. They may be removed when no LF helpers are running.

A `reused total=...` timing row describes the **previous actual render**, not new
decoding or transfer. Normal totals exclude receipt publication and later stdout
publication. LF may still invoke the helper twice; only the redundant image work
is suppressed. A crash after delivery but before publication can still cause a
retry, not strict exactly-once delivery.

See [FLICKER.md](FLICKER.md) for evidence and validation limits. No synchronized-
output mode was added: although it helped a replay, truncation/disconnect recovery
in Herdr's headless terminal was not established.

## Historical bulk terminal transport

See [TRANSPORT.md](TRANSPORT.md) for the fixed ~20 MiB PTY/Ghostty/SSH/LF
comparison, CPU samples, capture controls, and measurement limitations. The
investigation did not change production settings.

## Historical PNG versus raw RGB measurements

These historical measurements use the helper-resized path at identical target
pixels. Current production retains full resolution instead.

At identical pixels, PNG row prediction substantially beats the previous raw
RGB + fast zlib transport. We use PNG Fast/Paeth (`f=100`), with no extra `o=z`
compression. This does not change the resized pixels or add temporary PNG files.

```text
JPEG/PNG/ARW → decode/orient → resize → PNG Fast/Paeth → base64 → LF → terminal
```

NAS, release build, five-run codec medians; source `IMG_1795.jpg`, resized to
1338×1784 (2379×1784 bounds), same Cargo.lock as production:

| Encoding | Encode time | Payload bytes | Base64 bytes (before framing) |
|---|---:|---:|---:|
| Raw RGB + fast zlib (old) | 36.2 ms | 5,373,789 | 7,165,052 |
| PNG Fast/Paeth | 9.7 ms | 3,807,354 | 5,076,472 |
| PNG balanced/adaptive | 377.8 ms | 3,246,976 | 4,329,304 |

The fast PNG wins CPU time and traffic (29% fewer bytes). Stronger PNG
compression saves more bytes but is counterproductive for latency. Separate
local ARW-embedded-JPEG and synthetic alpha-screen tests also favored Fast/Paeth;
outputs were decoded and checked pixel-for-pixel, including alpha.

A real NAS LF client benchmark continuously drained a PTY to a fast sink, so it
measures the LF/helper path **without SSH/Ghostty rendering**. Eight warm image
switches after one warmup, identical 1338×1784 pixels, CPU profiling enabled:

| Pipeline | Median Rust total | Protocol assembly | LF client CPU samples over 9 previews |
|---|---:|---:|---:|
| Old raw RGB + escaped batches | 152 ms | 32–33 ms | 540 ms |
| PNG + escaped batches | 102.5 ms | 22–24 ms | 420 ms |
| PNG + one literal source command | 83.5 ms | 2–3 ms | 270 ms |

LF parsing is a real cost, not the whole delivery bucket: sampled parser CPU
fell from 150 ms to 70 ms across the nine previews. These profiles also include
startup, UI redraw, GC, and tty syscalls; do not treat CPU samples as wall times
or infer the original 252 ms delivery was all LF. File setup was 1–2 ms and
notification rounded to 0 ms. A real terminal/SSH path can add backpressure and
rendering time. Your own larger photo is not this benchmark sample.

For an actual display-path LF CPU profile, quit normally to finalize the file:

```sh
lf -cpuprofile /tmp/lf.cpu /path/to/photo.jpg
go tool pprof -top -cum /tmp/lf.cpu
```

## Direct JPEG probe in Ghostty

On installed Ghostty `1.3.0-main+685daee01`, a separate raw-TTY probe (no LF,
SSH, or multiplexer) displayed a 152,985-byte PNG through `f=100` and returned
`OK`. The corresponding 35,217-byte JPEG did not display. A valid 1,173-byte
JPEG fitting in one Kitty packet explicitly returned `EINVAL: invalid data`
under `f=100`; its dimensions were independently decoded successfully by macOS.
Both single- and multi-packet PNG controls worked. JPEG under speculative
`f=200` also did not display (no reply). These are installed-build results, not
a claim about every possible future extension: this build does not accept JPEG
transparently in its PNG slot, so changing JPEG quality alone cannot enable
JPEG passthrough on the current path.

## Historical no-resize / terminal-side scaling probe

A separate Ghostty `1.3.0-main+685daee01` raw-TTY test uploaded the full
1512×2016 PNG once, then replaced the same image/placement ID without another
upload. The simulated preview box was 768×918 pixels (48×27 cells, 16×34 pixels
per cell). All three placements returned `OK` and were screenshot-verified:

- No `c`/`r`: native pixel-size placement, clipped by terminal boundaries, not
  fitted to the preview box. With the current `C=1` cursor-preserving behavior,
  it can also overdraw the preview footer; the terminal does not know LF's box.
- `c=43,r=27`: Ghostty scales the full image to 688×918 display pixels. The
  helper would calculate aspect-fitting cell dimensions; cell rounding applies.
- `x=744,y=1098,w=768,h=918`, no `c`/`r`: a native-size bottom-right crop,
  contained in the box. Changing the crop gives panning without image reupload.

This used one `a=t,f=100` upload and repeated `a=p` updates to the same placement
ID, not deletion/reupload between modes. These are transient terminal image
resources, not a persistent file cache. A first probe which deleted/cleared the
unplaced image returned `ENOENT`; the successful run retained it throughout.

Full-resolution PNG was 5,097,780 bytes / 6,812,031 Kitty-stream bytes. Rust's
fitted 688×917 version was 1,118,796 bytes / 1,495,062 stream bytes: approximately
6.50 versus 1.43 MiB, **4.6× more traffic without resizing**. This is a sizing
and placement probe, not an end-to-end speed benchmark. Terminal-side scaling
can avoid helper resizing and enable later detail inspection, but does not
avoid full-image encoding/transmission/terminal decoding. Fit-on-load versus
full-resolution-on-demand is therefore a tradeoff, not a free latency win.
The probe did not change production sizing or LF key bindings. A subsequent
full-resolution/terminal-scaling production experiment was rolled back because
of the increased conversion and transfer cost. Current production explicitly
accepts that first-transfer cost for resident reuse. Pan bindings remain unimplemented.

## Historical raw-RGB JPEG measurements

NAS `/six_fourteen/SCREENCAPS/IMG_1795.jpg`: 800,048 bytes, 1512×2016.
Release build, warm files, stdout redirected to a temporary file:

| Target bound | Rust | kitten builtin | Rust protocol bytes |
|---|---:|---:|---:|
| 400×300 | 22–23 ms | 407–426 ms | 231,049 |
| 1280×1500 | 55–57 ms | 467–485 ms | 5,169,266 |

The first Rust small-preview run was 77 ms. These numbers **exclude** SSH
transport and terminal rendering. Large raw-RGB protocol payloads still matter;
measure before claiming equivalent end-to-end speedups.

## lf redraw synchronization

Direct `/dev/tty` writes race lf's UI drawing: the previewer runs on a separate
thread. This reproduced as a blank JPEG locally in plain Ghostty, without SSH or
Herdr. In normal lf mode, transmission and cleanup now use native `tty-write` on
lf's UI thread. The local opening/selection/full-redraw reproducer passes.

```text
Rust → private command file → one small lf source request → UI-thread tty-write
                              ← consumption acknowledgement ← shell builtin
```

The helper waits for acknowledgement through a private FIFO, then removes the
command file, FIFO, and private directory. Rejection and a five-second timeout
also clean up. Only a short notification crosses lf's server socket; bulk image
commands there can deadlock quitting under backpressure. The source file uses
one literal, single-quoted `tty-write` command, avoiding bulk escaping/copying.
Generated Kitty/base64 streams contain no apostrophes (checked before writing).
Source files do not have the remote socket scanner's 64 KiB line limit. Kitty
packets remain at most 4096 base64 bytes, with cursor save/restore around the
whole stream. Only the short source pathname needs double-quote escaping.
No placeholders, display delays, or persistent protocol cache are involved.

Socket discovery matches lf r42: `$XDG_RUNTIME_DIR/lf.sock`, otherwise
`${TMPDIR:-/tmp}/lf-UID/lf.sock`. `lf -single` has no server and retains raw tty
output (and therefore does not get the synchronization guarantee). Standalone
CLI rendering is unchanged apart from its PNG wire encoding. Abrupt termination
(e.g. SIGKILL/SIGHUP) can leave temporary files, as with other process-owned
temporary resources.
