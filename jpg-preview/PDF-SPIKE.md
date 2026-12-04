# Embedded PDF preview spike

**Historical experiment.** Hayro is now used by the [shared renderer](README.md)
for page-one previews without a PNG round-trip. These measurements describe the
[original spike revision](https://github.com/unphased/vim-config/tree/e965115/jpg-preview),
which used an opt-in feature and a PNG export example. Hayro bundles standard
substitute fonts and CMaps; no system PDF tools are required.

```text
PDF + page number → shared pdf::rasterize → RGBA + page count
                                             │
                                      spike PNG export
                                             │
                                  existing Kitty renderer
```

The PNG file is only the spike's inspection adapter. Production integration can
feed the RGBA buffer into the existing encoding path without a disk round-trip.

## Try it

From the repository root **at the original spike revision**:

```sh
make -C jpg-preview test-pdf-spike
bin=jpg-preview/target/release/examples/pdf-spike
$bin jpg-preview/tests/fixtures/pages.pdf /tmp/pdf-page.png       # page 1
$bin jpg-preview/tests/fixtures/pages.pdf /tmp/pdf-page.png 2     # page 2
$bin /tmp/pdf-page.png 65 22 0 2                                 # Kitty terminal
```

The example also accepts the ordinary five-argument image CLI so the size probe
links both the existing renderer and Hayro. Export arguments are
`INPUT.pdf OUTPUT.png [PAGE=1]`. The shared API is
`jpg_preview::pdf::rasterize(path, page_number)`, returning `PdfPage { image,
page_count }`. Pages are one-based; zero and out-of-range pages return errors.
No navigation keys or frontend state were added.

## Measurements

Apple Silicon macOS, default Cargo release settings, no stripping or LTO changes:

| Executable | Bytes | MiB |
| --- | ---: | ---: |
| Existing production CLI | 3,611,792 | 3.44 |
| Spike, including existing CLI + PDF backend/export adapter | 10,083,040 | 9.62 |
| Difference | 6,471,248 | 6.17 |

This is a probe, not an exact final dfdu size forecast: dead-code elimination and
its existing dependency graph will affect the result. Normal dependency packages
increase from 30 to 84 (+54); these do not compile in the default build.
`otool -L` on the spike lists only macOS `libiconv` and `libSystem`, no third-party
shared libraries.

Five fresh-process samples after one warmup, medians in milliseconds, first page,
1600-pixel longest edge. Both tools write a PNG. Hayro's raster column includes
file reading and parsing; wall columns also include startup, PNG encoding and
writing. Compression settings differ; this is not a renderer-only comparison.

| Input | Hayro raster | Hayro wall | Poppler wall |
| --- | ---: | ---: | ---: |
| Generated labeled vector/text page | 1.9 | 9.3 | 87.4 |
| Generated JPEG image + transparency | 5.5 | 13.9 | 132.8 |
| macOS OSD `Lock.pdf` vector icon | 2.7 | 10.9 | 91.2 |

Commands: `$bin INPUT OUTPUT.png` versus
`pdftoppm -f 1 -singlefile -scale-to 1600 -png INPUT OUTPUT_PREFIX`.
One `/usr/bin/time -l` run on the JPEG/alpha fixture reported 25.2 MiB maximum
RSS. These small inputs are sanity checks, **not** a broad real-world PDF corpus
or a guarantee for large scans, complex fonts, or pathological documents.

## Validation

- Five PDF tests cover page selection/count, bundled standard fonts, rotation,
  cropping, JPEG decoding, alpha/white backdrop, invalid input/page numbers, and
  an extremely narrow page. Existing Rust tests and lf shell tests also pass.
- The narrow-page test first reproduced a zero-width raster in Hayro's scale-only
  helper. Explicit integer raster bounds and `render_into` fix that in the adapter.
- A disposable background Ghostty instance was driven with `macwin`, without
  activation. Screenshots showed red **PDF PAGE 1**, replacement by blue
  **PDF PAGE 2**, and the JPEG/alpha fixture. Color checks confirmed both pages;
  the instance was closed and its owned process cleanup confirmed.
- Final raster exports were byte-identical to the images visually inspected.
  Temporary screenshots/measurements are under `/tmp/hayro-spike/`.
- `cargo clippy --locked --all-targets --features pdf-spike -- -D warnings` passes.

Fixtures are generated, non-personal PDFs: four labeled pages using unembedded
Helvetica; a JPEG with a half-opacity overlay; and a 41 × 100,000-point empty
page. The macOS icon was measured locally, not copied into this repository.

## Boundaries and next step

Reads use the existing 128 MiB encoded-input limit. Output is at most 1600 × 1600
RGBA (9.8 MiB); rotation/crop affect aspect ratio. These limits **do not** bound
Hayro's internal allocations or execution time. Upstream still documents
robustness/performance gaps. This in-process experiment is not a PDF sandbox.
Each call reparses the document; persistent caches are deliberately deferred.

Before promotion, a scan of 100 local `.pdf` files produced 99 uploads and
rejected one empty file. No process timed out or panicked; the slowest invocation
was about 1.2 s and peak process RSS was about 102 MiB. This checks robustness on
those files, not visual fidelity or safe handling of arbitrary PDFs.

Page 1 remains the default. Later navigation should carry the selected page
through the upload API and content/receipt keys, not merely alter placement.
