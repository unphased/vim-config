use flate2::read::ZlibDecoder;
use flate2::write::ZlibEncoder;
use image::codecs::png::{CompressionType, FilterType, PngEncoder};
use image::{GenericImageView, ImageEncoder, ImageFormat, ImageReader, RgbaImage};
use rayon::{ThreadPool, ThreadPoolBuilder};
use std::borrow::Cow;
use std::error::Error;
use std::hint::black_box;
use std::io::{self, Read, Write};
use std::path::Path;
use std::time::{Duration, Instant};

#[cfg(test)]
mod tests;

type Result<T> = std::result::Result<T, Box<dyn Error>>;
const USAGE: &str =
    "usage: image-transport-codec (INPUT.png|INPUT.jpg|INPUT.pdf|--noise) [REPEATS=7] [PDF_PAGE=1]";

#[derive(Clone, Copy)]
enum Layout {
    Rgb,
    Rgba,
}

impl Layout {
    fn color(self) -> image::ColorType {
        match self {
            Self::Rgb => image::ColorType::Rgb8,
            Self::Rgba => image::ColorType::Rgba8,
        }
    }
}

struct Raster {
    rgba: RgbaImage,
    rgb: Option<Vec<u8>>,
    png_layout: Layout,
}

impl Raster {
    fn new(rgba: RgbaImage, source_has_alpha: bool) -> Self {
        let rgb = rgba
            .pixels()
            .all(|p| p[3] == 255)
            .then(|| rgba.pixels().flat_map(|p| [p[0], p[1], p[2]]).collect());
        // As in kitty-preview, retain the alpha channel for PNGs if the source had one.
        let png_layout = if source_has_alpha || rgb.is_none() {
            Layout::Rgba
        } else {
            Layout::Rgb
        };
        Self {
            rgba,
            rgb,
            png_layout,
        }
    }

    fn pixels(&self, layout: Layout) -> &[u8] {
        match layout {
            Layout::Rgb => self.rgb.as_deref().expect("RGB requires an opaque raster"),
            Layout::Rgba => self.rgba.as_raw(),
        }
    }
}

#[derive(Clone, Copy)]
enum Codec {
    Png(CompressionType, FilterType),
    MtPng,
    Raw(Layout),
    Zlib(Layout),
}

impl Codec {
    fn layout(self, raster: &Raster) -> Layout {
        match self {
            Self::Png(..) | Self::MtPng => raster.png_layout,
            Self::Raw(layout) | Self::Zlib(layout) => layout,
        }
    }

    fn encode<'a>(self, raster: &'a Raster, pool: Option<&ThreadPool>) -> Result<Cow<'a, [u8]>> {
        let layout = self.layout(raster);
        let pixels = black_box(raster.pixels(layout));
        let (width, height) = raster.rgba.dimensions();
        let payload = match self {
            Self::Png(compression, filter) => {
                let mut bytes = Vec::new();
                PngEncoder::new_with_quality(&mut bytes, compression, filter).write_image(
                    pixels,
                    width,
                    height,
                    layout.color().into(),
                )?;
                bytes
            }
            Self::MtPng => {
                use mtpng::{encoder, ColorType, CompressionLevel, Filter, Header, Mode};
                let mut header = Header::new();
                header.set_size(width, height)?;
                header.set_color(
                    match layout {
                        Layout::Rgb => ColorType::Truecolor,
                        Layout::Rgba => ColorType::TruecolorAlpha,
                    },
                    8,
                )?;
                let mut options = encoder::Options::new();
                options.set_thread_pool(pool.expect("mtpng requires an explicit pool"))?;
                options.set_compression_level(CompressionLevel::Fast)?;
                options.set_filter_mode(Mode::Fixed(Filter::Paeth))?;
                let mut encoder = encoder::Encoder::new(Vec::new(), &options);
                encoder.write_header(&header)?;
                encoder.write_image_rows(pixels)?;
                encoder.finish()?
            }
            Self::Raw(_) => return Ok(Cow::Borrowed(pixels)),
            Self::Zlib(_) => {
                let mut encoder = ZlibEncoder::new(Vec::new(), flate2::Compression::fast());
                encoder.write_all(pixels)?;
                encoder.finish()?
            }
        };
        Ok(Cow::Owned(payload))
    }

    fn decode(self, payload: &[u8]) -> Result<Decoded<'_>> {
        Ok(match self {
            Self::Png(..) | Self::MtPng => Decoded::Png(image::load_from_memory_with_format(
                payload,
                ImageFormat::Png,
            )?),
            Self::Raw(_) => Decoded::Bytes(Cow::Borrowed(payload)),
            Self::Zlib(_) => {
                let mut bytes = Vec::new();
                ZlibDecoder::new(payload).read_to_end(&mut bytes)?;
                Decoded::Bytes(Cow::Owned(bytes))
            }
        })
    }

    fn upload_bytes(self, dimensions: (u32, u32), payload_len: usize) -> (usize, usize) {
        let (format, compression) = match self {
            Self::Png(..) | Self::MtPng => (100, ""),
            Self::Raw(Layout::Rgb) => (24, ""),
            Self::Raw(Layout::Rgba) => (32, ""),
            Self::Zlib(Layout::Rgb) => (24, ",o=z"),
            Self::Zlib(Layout::Rgba) => (32, ",o=z"),
        };
        // Same 3072-byte payload chunks and upload-only framing as kitty-preview.
        // Only the raw format/compression keys differ. All m flags are one digit.
        let base64 = base64::encoded_len(payload_len, true).expect("base64 length overflow");
        let chunks = payload_len.div_ceil(3072);
        if chunks == 0 {
            return (0, 0);
        }
        let (width, height) = dimensions;
        let first = format!(
            "\x1b_Ga=t,f={format}{compression},s={width},v={height},i=424242,q=2,m=0;\x1b\\"
        );
        let continuation = b"\x1b_Gm=0;\x1b\\";
        (
            base64,
            base64 + first.len() + (chunks - 1) * continuation.len(),
        )
    }
}

enum Decoded<'a> {
    Png(image::DynamicImage),
    Bytes(Cow<'a, [u8]>),
}

impl Decoded<'_> {
    fn matches(&self, raster: &Raster, layout: Layout) -> bool {
        let pixels = raster.pixels(layout);
        match self {
            Self::Png(image) => {
                image.dimensions() == raster.rgba.dimensions()
                    && image.color() == layout.color()
                    && image.as_bytes() == pixels
            }
            Self::Bytes(bytes) => bytes.as_ref() == pixels,
        }
    }
}

fn candidates(raster: &Raster) -> Vec<(&'static str, Codec, usize)> {
    use Codec::*;
    use Layout::*;
    let mut cases = vec![
        (
            "png_fast_paeth",
            Png(CompressionType::Fast, FilterType::Paeth),
            1,
        ),
        (
            "png_fast_nofilter",
            Png(CompressionType::Fast, FilterType::NoFilter),
            1,
        ),
        (
            "png_balanced_adaptive",
            Png(CompressionType::Default, FilterType::Adaptive),
            1,
        ),
        ("raw_rgba", Raw(Rgba), 1),
        ("raw_rgba_zlib_fast", Zlib(Rgba), 1),
    ];
    if raster.rgb.is_some() {
        cases.extend([
            ("raw_rgb", Raw(Rgb), 1),
            ("raw_rgb_zlib_fast", Zlib(Rgb), 1),
        ]);
    }
    cases.extend([1, 2, 4].map(|threads| ("mtpng_fast_paeth", MtPng, threads)));
    cases
}

fn process_cpu_time() -> io::Result<Duration> {
    let mut clock = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    // SAFETY: clock points to an initialized, writable timespec on the stack.
    if unsafe { libc::clock_gettime(libc::CLOCK_PROCESS_CPUTIME_ID, &mut clock) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(Duration::new(clock.tv_sec as u64, clock.tv_nsec as u32))
}

fn median_ms(samples: &mut [Duration]) -> f64 {
    samples.sort_unstable();
    let hi = samples.len() / 2;
    let lo = (samples.len() - 1) / 2;
    (samples[lo].as_secs_f64() + samples[hi].as_secs_f64()) * 500.
}

fn benchmark(
    output: &mut impl Write,
    input: &str,
    page: &str,
    raster: &Raster,
    repeats: usize,
) -> Result<()> {
    let (width, height) = raster.rgba.dimensions();
    writeln!(output, "input,page,width,height,candidate,threads,repeats,encode_ms,encode_cpu_ms,decode_ms,payload_bytes,base64_bytes,kitty_upload_bytes,pool_setup_ms")?;
    for (name, codec, threads) in candidates(raster) {
        let (pool, pool_setup_ms) = if matches!(codec, Codec::MtPng) {
            let start = Instant::now();
            let pool = ThreadPoolBuilder::new().num_threads(threads).build()?;
            // Ensure every worker is awake; build() alone can return before startup.
            pool.broadcast(|_| ());
            let ms = start.elapsed().as_secs_f64() * 1000.;
            eprintln!("mtpng threads={threads} pool_setup_ms={ms:.6}");
            (Some(pool), ms)
        } else {
            (None, 0.)
        };
        let payload = codec.encode(raster, pool.as_ref())?;
        if !codec
            .decode(&payload)?
            .matches(raster, codec.layout(raster))
        {
            return Err(format!("{name} failed pixel round trip").into());
        }
        let payload_len = payload.len();
        drop(payload);
        let (base64, wire) = codec.upload_bytes((width, height), payload_len);
        let mut encode = Vec::with_capacity(repeats);
        let mut cpu = Vec::with_capacity(repeats);
        let mut decode = Vec::with_capacity(repeats);
        for _ in 0..repeats {
            let cpu_start = process_cpu_time()?;
            let start = Instant::now();
            let sample = black_box(codec.encode(raster, pool.as_ref())?);
            let elapsed = start.elapsed();
            let cpu_elapsed = process_cpu_time()?.saturating_sub(cpu_start);
            encode.push(elapsed);
            cpu.push(cpu_elapsed);
            let start = Instant::now();
            let decoded = black_box(codec.decode(black_box(sample.as_ref()))?);
            decode.push(start.elapsed());
            drop(decoded);
        }
        writeln!(output, "{input},{page},{width},{height},{name},{threads},{repeats},{:.6},{:.6},{:.6},{},{base64},{wire},{pool_setup_ms:.6}",
            median_ms(&mut encode), median_ms(&mut cpu), median_ms(&mut decode), payload_len)?;
    }
    Ok(())
}

fn load(input: &str, page: Option<usize>) -> Result<Raster> {
    if let Some(page) = page {
        return Ok(Raster::new(
            kitty_preview::pdf::rasterize(Path::new(input), page)?.image,
            true,
        ));
    }
    if input == "--noise" {
        let mut state = 0x1234_5678_u32;
        let noise = RgbaImage::from_fn(1600, 1600, |_, _| {
            state ^= state << 13;
            state ^= state >> 17;
            state ^= state << 5;
            let [r, g, b, _] = state.to_le_bytes();
            image::Rgba([r, g, b, 255])
        });
        return Ok(Raster::new(noise, false));
    }
    let reader = ImageReader::open(input)?.with_guessed_format()?;
    if !matches!(reader.format(), Some(ImageFormat::Png | ImageFormat::Jpeg)) {
        return Err("expected a PNG, JPEG or .pdf input".into());
    }
    let decoded = reader.decode()?;
    let color = decoded.color();
    if !matches!(
        color,
        image::ColorType::L8
            | image::ColorType::La8
            | image::ColorType::Rgb8
            | image::ColorType::Rgba8
    ) {
        return Err(
            "input must decode to 8-bit channels (Kitty raw formats); refusing to reduce precision"
                .into(),
        );
    }
    Ok(Raster::new(decoded.into_rgba8(), color.has_alpha()))
}

fn run() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let input = args.next().ok_or(USAGE)?;
    if input == "--help" || input == "-h" {
        println!("{USAGE}");
        return Ok(());
    }
    let repeats = args
        .next()
        .map(|value| value.parse::<usize>())
        .transpose()?
        .unwrap_or(7);
    let requested_page = args
        .next()
        .map(|value| value.parse::<usize>())
        .transpose()?;
    let pdf = Path::new(&input)
        .extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| ext.eq_ignore_ascii_case("pdf"));
    if repeats == 0 || args.next().is_some() || (!pdf && requested_page.is_some()) {
        return Err(USAGE.into());
    }
    let page = pdf.then_some(requested_page.unwrap_or(1));
    let start = Instant::now();
    let raster = load(&input, page)?;
    eprintln!(
        "input={input:?} input_setup_ms={:.6}",
        start.elapsed().as_secs_f64() * 1000.
    );
    let quoted_input = format!("\"{}\"", input.replace('"', "\"\""));
    let page = page.map(|page| page.to_string()).unwrap_or_default();
    benchmark(
        &mut io::stdout().lock(),
        &quoted_input,
        &page,
        &raster,
        repeats,
    )
}

fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}
