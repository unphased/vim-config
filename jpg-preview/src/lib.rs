use std::error::Error;
use std::fs::File;
use std::io::{self, Cursor, Read, Write};
use std::time::{Duration, Instant};

mod arw;
#[cfg(unix)]
mod cli;
#[cfg(unix)]
mod lf;
pub mod pdf;

use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use fast_image_resize as fir;
use image::codecs::png::{CompressionType, FilterType, PngEncoder};
use image::{
    ColorType, DynamicImage, ImageDecoder, ImageEncoder, ImageFormat, ImageReader, Limits,
};

const MAX_PIXELS: u64 = 64_000_000;
const MAX_DECODE_BYTES: u64 = 512 * 1024 * 1024;
const MAX_ENCODED_BYTES: u64 = 128 * 1024 * 1024;
#[cfg(any(unix, test))]
const IMAGE_ID: u32 = 424_242;
const BASE64_CHUNK: usize = 4096;

// Timing details are consumed by the Unix CLI, not the portable upload API.
#[cfg_attr(not(unix), allow(dead_code))]
struct PreparedImage {
    width: u32,
    height: u32,
    payload: Vec<u8>,
    timings: Timings,
}

#[cfg_attr(not(unix), allow(dead_code))]
#[derive(Clone, Copy, Debug, Default)]
struct Timings {
    read: Duration,
    decode: Duration,
    orient: Duration,
    resize: Duration,
    compress: Duration,
    encode: Duration,
    stage_file: Duration,
    notify: Duration,
    lf_wait: Duration,
    total: Duration,
    input_bytes: usize,
    wire_bytes: usize,
}

#[cfg(any(unix, test))]
impl Timings {
    fn line(&self, width: u32, height: u32) -> String {
        let ms = |duration: Duration| (duration.as_secs_f64() * 1000.0).round() as u64;
        let mut stages = [
            ("lf-wait", self.lf_wait),
            ("protocol", self.encode),
            ("compress", self.compress),
            ("resize", self.resize),
            ("orientation", self.orient),
            ("decode", self.decode),
            ("file", self.stage_file),
            ("read", self.read),
            ("notify", self.notify),
        ];
        stages.sort_by_key(|(_, duration)| std::cmp::Reverse(*duration));
        let stages = stages
            .map(|(name, duration)| format!("{name}={}", ms(duration)))
            .join(" ");
        format!(
            "total={}ms {stages} {}>{} {}x{}",
            ms(self.total),
            byte_size(self.input_bytes),
            byte_size(self.wire_bytes),
            width,
            height,
        )
    }
}

#[cfg(any(unix, test))]
fn byte_size(bytes: usize) -> String {
    if bytes >= 1024 * 1024 {
        format!("{:.1}MiB", bytes as f64 / (1024.0 * 1024.0))
    } else if bytes >= 1024 {
        format!("{}KiB", bytes.div_ceil(1024))
    } else {
        format!("{bytes}B")
    }
}

#[cfg(unix)]
#[doc(hidden)]
pub fn cli_main() {
    cli::cli_main();
}

/// Returns whether the path has a supported JPEG, PNG, ARW, or PDF extension.
/// This does not inspect the file contents.
pub fn is_supported_image(path: &std::path::Path) -> bool {
    path.extension().is_some_and(|extension| {
        ["jpg", "jpeg", "png", "arw", "pdf"]
            .iter()
            .any(|supported| extension.eq_ignore_ascii_case(supported))
    })
}

/// Returns the pixel dimensions after EXIF orientation, without decoding pixels.
/// ARW files use the same embedded JPEG and orientation override as rendering.
/// For PDF page dimensions, use the dimensions returned with the upload.
pub fn dimensions(path: &std::path::Path) -> Result<(u32, u32), Box<dyn Error>> {
    let mut file = File::open(path)?;
    if path
        .extension()
        .is_some_and(|ext| ext.eq_ignore_ascii_case("arw"))
    {
        let extracted = arw::extract(&mut file)?;
        let mut reader = ImageReader::new(Cursor::new(extracted.bytes)).with_guessed_format()?;
        if reader.format() != Some(ImageFormat::Jpeg) {
            return Err("ARW embedded payload is not a JPEG image".into());
        }
        reader.limits(decode_limits());
        return oriented_dimensions(reader.into_decoder()?, extracted.orientation);
    }
    if file.metadata()?.len() > MAX_ENCODED_BYTES {
        return Err("encoded image exceeds input size limit".into());
    }
    let mut reader = ImageReader::new(io::BufReader::new(file)).with_guessed_format()?;
    if !matches!(reader.format(), Some(ImageFormat::Jpeg | ImageFormat::Png)) {
        return Err("input is not a supported JPEG or PNG image".into());
    }
    reader.limits(decode_limits());
    oriented_dimensions(reader.into_decoder()?, None)
}

fn oriented_dimensions(
    mut decoder: impl ImageDecoder,
    orientation_override: Option<image::metadata::Orientation>,
) -> Result<(u32, u32), Box<dyn Error>> {
    let (width, height) = decoder.dimensions();
    if u64::from(width) * u64::from(height) > MAX_PIXELS {
        return Err(format!("image exceeds the {MAX_PIXELS}-pixel safety limit").into());
    }
    let orientation = match orientation_override {
        Some(orientation) => orientation,
        None => decoder.orientation()?,
    };
    Ok(if orientation.to_exif() >= 5 {
        (height, width)
    } else {
        (width, height)
    })
}

/// Upload original-resolution, oriented image pixels (or PDF page one) and place
/// them in a cell rectangle.
/// Coordinates are zero-based. Callers choose aspect-fitting cell dimensions.
/// Use `place_image` to move or resize the same terminal image without uploading again.
pub fn render(
    path: &std::path::Path,
    cells_w: usize,
    cells_h: usize,
    x: usize,
    y: usize,
    image_id: u32,
) -> Result<Vec<u8>, Box<dyn Error>> {
    if cells_w == 0 || cells_h == 0 || image_id == 0 {
        return Err("cell dimensions and image ID must be greater than zero".into());
    }
    let prepared = prepare_path(path, usize::MAX, usize::MAX)?;
    let mut output = Vec::new();
    emit_kitty_placement(
        &mut output,
        &prepared,
        x,
        y,
        image_id,
        Some((cells_w, cells_h)),
    )?;
    Ok(output)
}

/// A prepared Kitty upload and its oriented pixel dimensions.
pub struct ImageUpload {
    pub stream: Vec<u8>,
    pub dimensions: (u32, u32),
}

/// Encode an original-resolution, oriented image (or PDF page one) without displaying it.
/// Returns the upload stream and its pixel dimensions. No terminal I/O is performed.
pub fn upload_image(path: &std::path::Path, image_id: u32) -> Result<ImageUpload, Box<dyn Error>> {
    if image_id == 0 {
        return Err("image ID must be greater than zero".into());
    }
    let prepared = prepare_path(path, usize::MAX, usize::MAX)?;
    let mut output = Vec::new();
    emit_upload(&mut output, &prepared, image_id)?;
    Ok(ImageUpload {
        stream: output,
        dimensions: (prepared.width, prepared.height),
    })
}

/// Replace placement 1 of a resident image without sending pixel data.
/// Coordinates are zero-based cells. The caller supplies aspect-fitting bounds.
pub fn place_image(
    cells_w: usize,
    cells_h: usize,
    x: usize,
    y: usize,
    image_id: u32,
) -> Result<Vec<u8>, Box<dyn Error>> {
    if cells_w == 0 || cells_h == 0 || image_id == 0 {
        return Err("cell dimensions and image ID must be greater than zero".into());
    }
    let mut output = Vec::new();
    emit_placement(&mut output, x, y, image_id, Some((cells_w, cells_h)))?;
    Ok(output)
}

/// Hide all placements while keeping the image's pixels resident in the terminal.
/// Panics if `image_id` is zero.
pub fn hide_image(image_id: u32) -> Vec<u8> {
    assert_ne!(image_id, 0, "image ID must be nonzero");
    format!("\x1b_Ga=d,d=i,i={image_id},q=2\x1b\\").into_bytes()
}

/// Return the Kitty command that deletes the specified image and its placements.
/// Panics if `image_id` is zero, which does not identify a Kitty image.
pub fn delete_image(image_id: u32) -> Vec<u8> {
    assert_ne!(image_id, 0, "image ID must be nonzero");
    format!("\x1b_Ga=d,d=I,i={image_id},q=2\x1b\\").into_bytes()
}

fn prepare_path(
    path: &std::path::Path,
    max_width: usize,
    max_height: usize,
) -> Result<PreparedImage, Box<dyn Error>> {
    let started = Instant::now();
    let is_arw = path
        .extension()
        .is_some_and(|extension| extension.to_string_lossy().eq_ignore_ascii_case("arw"));
    if is_arw {
        let extracted = arw::extract(&mut File::open(path)?)?;
        let input_bytes = extracted.bytes.len();
        let mut reader = ImageReader::new(Cursor::new(extracted.bytes)).with_guessed_format()?;
        if reader.format() != Some(ImageFormat::Jpeg) {
            return Err("ARW embedded payload is not a JPEG image".into());
        }
        reader.limits(decode_limits());
        let decoder = reader.into_decoder()?;
        let read = started.elapsed();
        let mut prepared =
            prepare_with_orientation(decoder, max_width, max_height, extracted.orientation)?;
        prepared.timings.read = read;
        prepared.timings.input_bytes = input_bytes;
        return Ok(prepared);
    }

    // Bound actual reads because image decoders buffer input before checking limits.
    let encoded = read_bounded(File::open(path)?, MAX_ENCODED_BYTES)?;
    let input_bytes = encoded.len();
    if encoded.starts_with(b"%PDF-") {
        let read = started.elapsed();
        let started = Instant::now();
        let page = pdf::rasterize_bytes(encoded, 1)?;
        let image = DynamicImage::ImageRgba8(page.image).into_rgb8();
        let (width, height) = image.dimensions();
        let timings = Timings {
            read,
            decode: started.elapsed(),
            input_bytes,
            ..Timings::default()
        };
        return encode_png(image.as_raw(), width, height, ColorType::Rgb8, timings);
    }
    let mut reader = ImageReader::new(Cursor::new(encoded)).with_guessed_format()?;
    if !matches!(reader.format(), Some(ImageFormat::Jpeg | ImageFormat::Png)) {
        return Err("input is not a supported JPEG, PNG or PDF".into());
    }
    reader.limits(decode_limits());
    let decoder = reader.into_decoder()?;
    let read = started.elapsed();
    let mut prepared = prepare(decoder, max_width, max_height)?;
    prepared.timings.read = read;
    prepared.timings.input_bytes = input_bytes;
    Ok(prepared)
}

fn decode_limits() -> Limits {
    let mut limits = Limits::default();
    limits.max_image_width = Some(u16::MAX.into());
    limits.max_image_height = Some(u16::MAX.into());
    limits.max_alloc = Some(MAX_DECODE_BYTES);
    limits
}

fn read_bounded(input: impl Read, max_bytes: u64) -> io::Result<Vec<u8>> {
    let mut encoded = Vec::new();
    input.take(max_bytes + 1).read_to_end(&mut encoded)?;
    if encoded.len() as u64 > max_bytes {
        return Err(io::Error::other(format!(
            "encoded input exceeds size limit ({max_bytes} bytes)"
        )));
    }
    Ok(encoded)
}

fn prepare(
    decoder: impl ImageDecoder,
    max_width: usize,
    max_height: usize,
) -> Result<PreparedImage, Box<dyn Error>> {
    prepare_with_orientation(decoder, max_width, max_height, None)
}

fn prepare_with_orientation(
    mut decoder: impl ImageDecoder,
    max_width: usize,
    max_height: usize,
    orientation_override: Option<image::metadata::Orientation>,
) -> Result<PreparedImage, Box<dyn Error>> {
    let (source_width, source_height) = decoder.dimensions();
    if u64::from(source_width) * u64::from(source_height) > MAX_PIXELS {
        return Err(format!("image exceeds the {MAX_PIXELS}-pixel safety limit").into());
    }
    if max_width == 0 || max_height == 0 {
        return Err("target pixel dimensions must be greater than zero".into());
    }

    let mut timings = Timings::default();
    let started = Instant::now();
    let orientation = match orientation_override {
        Some(orientation) => orientation,
        None => decoder.orientation()?,
    };
    let mut decoded = DynamicImage::from_decoder(decoder)?;
    timings.decode = started.elapsed();
    let started = Instant::now();
    decoded.apply_orientation(orientation);
    timings.orient = started.elapsed();
    let started = Instant::now();
    let has_alpha = decoded.color().has_alpha();
    let (width, height) = fit_dimensions(decoded.width(), decoded.height(), max_width, max_height);
    let (pixels, color_type) = if has_alpha {
        let source = decoded.into_rgba8();
        let pixels = if width == source.width() && height == source.height() {
            source.into_raw()
        } else {
            let src = fir::images::Image::from_vec_u8(
                source.width(),
                source.height(),
                source.into_raw(),
                fir::PixelType::U8x4,
            )?;
            let mut dst = fir::images::Image::new(width, height, fir::PixelType::U8x4);
            let options = fir::ResizeOptions::new()
                .resize_alg(fir::ResizeAlg::Convolution(fir::FilterType::Bilinear));
            fir::Resizer::new().resize(&src, &mut dst, Some(&options))?;
            dst.into_vec()
        };
        (pixels, ColorType::Rgba8)
    } else {
        let source = decoded.into_rgb8();
        let pixels = if width == source.width() && height == source.height() {
            source.into_raw()
        } else {
            let src = fir::images::Image::from_vec_u8(
                source.width(),
                source.height(),
                source.into_raw(),
                fir::PixelType::U8x3,
            )?;
            let mut dst = fir::images::Image::new(width, height, fir::PixelType::U8x3);
            let options = fir::ResizeOptions::new()
                .resize_alg(fir::ResizeAlg::Convolution(fir::FilterType::Bilinear));
            fir::Resizer::new().resize(&src, &mut dst, Some(&options))?;
            dst.into_vec()
        };
        (pixels, ColorType::Rgb8)
    };
    timings.resize = started.elapsed();
    encode_png(&pixels, width, height, color_type, timings)
}

fn encode_png(
    pixels: &[u8],
    width: u32,
    height: u32,
    color_type: ColorType,
    mut timings: Timings,
) -> Result<PreparedImage, Box<dyn Error>> {
    let started = Instant::now();
    let mut payload = Vec::new();
    PngEncoder::new_with_quality(&mut payload, CompressionType::Fast, FilterType::Paeth)
        .write_image(pixels, width, height, color_type.into())?;
    timings.compress = started.elapsed();
    Ok(PreparedImage {
        width,
        height,
        payload,
        timings,
    })
}

fn fit_dimensions(
    source_width: u32,
    source_height: u32,
    max_width: usize,
    max_height: usize,
) -> (u32, u32) {
    let scale = (max_width as f64 / f64::from(source_width))
        .min(max_height as f64 / f64::from(source_height))
        .min(1.0);
    let width = (f64::from(source_width) * scale).round().max(1.0) as u32;
    let height = (f64::from(source_height) * scale).round().max(1.0) as u32;
    (width, height)
}

#[cfg(test)]
fn emit_kitty(
    output: &mut impl Write,
    image: &PreparedImage,
    x: usize,
    y: usize,
) -> io::Result<()> {
    emit_kitty_placement(output, image, x, y, IMAGE_ID, None)
}

fn emit_kitty_placement(
    output: &mut impl Write,
    image: &PreparedImage,
    x: usize,
    y: usize,
    image_id: u32,
    cells: Option<(usize, usize)>,
) -> io::Result<()> {
    // Validate placement before emitting a potentially large upload.
    let mut placement = Vec::new();
    emit_placement(&mut placement, x, y, image_id, cells)?;
    emit_upload(output, image, image_id)?;
    output.write_all(&placement)
}

fn emit_upload(output: &mut impl Write, image: &PreparedImage, image_id: u32) -> io::Result<()> {
    let chunk_size = (BASE64_CHUNK / 4) * 3;
    let chunk_count = image.payload.len().div_ceil(chunk_size);
    for (index, chunk) in image.payload.chunks(chunk_size).enumerate() {
        let more = usize::from(index + 1 < chunk_count);
        if index == 0 {
            write!(
                output,
                "\x1b_Ga=t,f=100,s={},v={},i={},q=2,m={more};",
                image.width, image.height, image_id
            )?;
        } else {
            write!(output, "\x1b_Gm={more};")?;
        }
        output.write_all(STANDARD.encode(chunk).as_bytes())?;
        output.write_all(b"\x1b\\")?;
    }
    Ok(())
}

fn emit_placement(
    output: &mut impl Write,
    x: usize,
    y: usize,
    image_id: u32,
    cells: Option<(usize, usize)>,
) -> io::Result<()> {
    let column = x
        .checked_add(1)
        .ok_or_else(|| io::Error::other("X coordinate overflow"))?;
    let row = y
        .checked_add(1)
        .ok_or_else(|| io::Error::other("Y coordinate overflow"))?;
    write!(
        output,
        "\x1b7\x1b[{row};{column}H\x1b_Ga=p,i={image_id},p=1,q=2,C=1"
    )?;
    // The CLI omits one axis so Kitty preserves the original pixel aspect.
    // Both axes are supplied by callers that already fit a cell rectangle.
    if let Some((width, height)) = cells {
        if width > 0 {
            write!(output, ",c={width}")?;
        }
        if height > 0 {
            write!(output, ",r={height}")?;
        }
    }
    output.write_all(b";\x1b\\\x1b8")
}

#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(unix)]
    use crate::cli::{parse_args, parse_cell_pixels, parse_control_args};
    use image::codecs::jpeg::JpegEncoder;
    use image::RgbImage;
    #[cfg(unix)]
    use std::ffi::OsString;
    use std::io::Cursor;

    fn jpeg_with_orientation(width: u32, height: u32, orientation: u16) -> Vec<u8> {
        let image = RgbImage::from_fn(width, height, |x, y| {
            image::Rgb([(x * 51) as u8, (y * 83) as u8, ((x + y) * 37) as u8])
        });
        let mut jpeg = Vec::new();
        JpegEncoder::new_with_quality(&mut jpeg, 100)
            .encode_image(&DynamicImage::ImageRgb8(image))
            .unwrap();
        let exif = [
            b'E',
            b'x',
            b'i',
            b'f',
            0,
            0,
            b'I',
            b'I',
            42,
            0,
            8,
            0,
            0,
            0,
            1,
            0,
            0x12,
            0x01,
            3,
            0,
            1,
            0,
            0,
            0,
            orientation as u8,
            (orientation >> 8) as u8,
            0,
            0,
            0,
            0,
            0,
            0,
        ];
        let mut with_exif = vec![0xff, 0xd8, 0xff, 0xe1, 0, exif.len() as u8 + 2];
        with_exif.extend_from_slice(&exif);
        with_exif.extend_from_slice(&jpeg[2..]);
        with_exif
    }

    fn decode_test_jpeg(bytes: &[u8], max_width: usize, max_height: usize) -> PreparedImage {
        let reader = ImageReader::new(Cursor::new(bytes))
            .with_guessed_format()
            .unwrap();
        prepare(reader.into_decoder().unwrap(), max_width, max_height).unwrap()
    }

    fn parse_protocol(output: &[u8]) -> (String, Vec<u8>) {
        let text = String::from_utf8(output.to_vec()).unwrap();
        let mut encoded = String::new();
        let mut header = String::new();
        for (index, packet) in text.split("\x1b_G").skip(1).enumerate() {
            let (fields, rest) = packet.split_once(';').unwrap();
            if index == 0 {
                header = fields.to_owned();
            }
            let (chunk, _) = rest.split_once("\x1b\\").unwrap();
            encoded.push_str(chunk);
        }
        (header, STANDARD.decode(encoded).unwrap())
    }

    fn decode_png(data: &[u8]) -> DynamicImage {
        ImageReader::new(Cursor::new(data))
            .with_guessed_format()
            .unwrap()
            .decode()
            .unwrap()
    }

    fn png(width: u32, height: u32, bytes: &[u8], color: ColorType) -> Vec<u8> {
        let mut encoded = Vec::new();
        PngEncoder::new_with_quality(&mut encoded, CompressionType::Fast, FilterType::Paeth)
            .write_image(bytes, width, height, color.into())
            .unwrap();
        encoded
    }

    fn decode_test_image(bytes: &[u8], max_width: usize, max_height: usize) -> PreparedImage {
        let reader = ImageReader::new(Cursor::new(bytes))
            .with_guessed_format()
            .unwrap();
        prepare(reader.into_decoder().unwrap(), max_width, max_height).unwrap()
    }

    #[test]
    fn kitty_payload_uses_lossless_png_transport() {
        let rgba = [255, 0, 0, 0, 0, 0, 255, 255];
        let encoded = png(2, 1, &rgba, ColorType::Rgba8);
        let prepared = decode_test_image(&encoded, 2, 1);
        let mut output = Vec::new();
        emit_kitty(&mut output, &prepared, 0, 0).unwrap();
        let (header, payload) = parse_protocol(&output);
        assert!(header.starts_with("a=t,f=100,s=2,v=1"));

        let decoded = decode_png(&payload).into_rgba8();
        assert_eq!(decoded.into_raw(), rgba);
    }

    #[test]
    fn png_rgba_is_preserved_at_native_size_and_alpha_correct_when_resized() {
        let rgba = [255, 0, 0, 0, 0, 0, 255, 255];
        let encoded = png(2, 1, &rgba, ColorType::Rgba8);
        let native = decode_test_image(&encoded, 2, 1);
        assert_eq!(decode_png(&native.payload).into_rgba8().into_raw(), rgba);
        let mut output = Vec::new();
        emit_kitty(&mut output, &native, 0, 0).unwrap();
        let (header, payload) = parse_protocol(&output);
        assert!(header.contains("f=100"));
        assert_eq!(decode_png(&payload).into_rgba8().into_raw(), rgba);

        let resized = decode_test_image(&encoded, 1, 1);
        let pixels = decode_png(&resized.payload).into_rgba8().into_raw();
        assert_eq!(pixels.len(), 4);
        assert!(
            pixels[0] < 10,
            "transparent red contaminated output: {pixels:?}"
        );
        assert!(pixels[2] > 240, "opaque blue was lost: {pixels:?}");
        assert!(
            (120..=136).contains(&pixels[3]),
            "unexpected output alpha: {pixels:?}"
        );
    }

    #[test]
    fn decodes_png_grayscale_and_sixteen_bit_pixels() {
        let gray = png(2, 1, &[32, 192], ColorType::L8);
        let decoded = decode_test_image(&gray, 2, 1);
        assert_eq!(
            decode_png(&decoded.payload).into_rgb8().into_raw(),
            [32, 32, 32, 192, 192, 192]
        );

        let values = [0x1234u16, 0xabcd];
        let raw = values
            .iter()
            .flat_map(|value| value.to_ne_bytes())
            .collect::<Vec<_>>();
        let sixteen = png(2, 1, &raw, ColorType::L16);
        let decoded = decode_test_image(&sixteen, 2, 1);
        let pixels = decode_png(&decoded.payload).into_rgb8().into_raw();
        assert_eq!(pixels.len(), 6);
        assert_eq!(&pixels[0..3], &[pixels[0]; 3]);
        assert_eq!(&pixels[3..6], &[pixels[3]; 3]);
        assert!(pixels[0] < pixels[3]);
    }

    #[test]
    fn all_eight_orientation_overrides_match_reference_pixel_positions() {
        let jpeg = jpeg_with_orientation(3, 2, 6);
        let reader = ImageReader::new(Cursor::new(jpeg.clone()))
            .with_guessed_format()
            .unwrap();
        let raw = DynamicImage::from_decoder(reader.into_decoder().unwrap())
            .unwrap()
            .into_rgb8();
        for exif in 1..=8 {
            let orientation = image::metadata::Orientation::from_exif(exif).unwrap();
            let mut expected = DynamicImage::ImageRgb8(raw.clone());
            expected.apply_orientation(orientation);
            let reader = ImageReader::new(Cursor::new(jpeg.clone()))
                .with_guessed_format()
                .unwrap();
            let prepared =
                prepare_with_orientation(reader.into_decoder().unwrap(), 10, 10, Some(orientation))
                    .unwrap();
            assert_eq!(
                (prepared.width, prepared.height),
                (expected.width(), expected.height())
            );
            assert_eq!(
                decode_png(&prepared.payload).into_rgb8().into_raw(),
                expected.into_rgb8().into_raw()
            );
        }
    }

    #[test]
    fn arw_orientation_overrides_embedded_jpeg_orientation_once() {
        let jpeg = jpeg_with_orientation(3, 2, 3);
        let jpeg_reader = ImageReader::new(Cursor::new(jpeg.clone()))
            .with_guessed_format()
            .unwrap();
        let mut expected = DynamicImage::from_decoder(jpeg_reader.into_decoder().unwrap()).unwrap();
        expected.apply_orientation(image::metadata::Orientation::Rotate90);
        let expected_pixels = expected.into_rgb8().into_raw();
        let ifd_offset = 8usize;
        let jpeg_offset = 64u32;
        let mut arw = vec![0; ifd_offset];
        arw[..2].copy_from_slice(b"II");
        arw[2..4].copy_from_slice(&42u16.to_le_bytes());
        arw[4..8].copy_from_slice(&(ifd_offset as u32).to_le_bytes());
        arw.extend_from_slice(&3u16.to_le_bytes());
        for (tag, kind, value) in [
            (0x0201u16, 4u16, jpeg_offset),
            (0x0202, 4, jpeg.len() as u32),
            (0x0112, 3, 6),
        ] {
            arw.extend_from_slice(&tag.to_le_bytes());
            arw.extend_from_slice(&kind.to_le_bytes());
            arw.extend_from_slice(&1u32.to_le_bytes());
            if kind == 3 {
                arw.extend_from_slice(&(value as u16).to_le_bytes());
                arw.extend_from_slice(&[0, 0]);
            } else {
                arw.extend_from_slice(&value.to_le_bytes());
            }
        }
        arw.extend_from_slice(&[0; 4]);
        arw.resize(jpeg_offset as usize, 0);
        arw.extend_from_slice(&jpeg);
        let path = std::env::temp_dir().join(format!("jpg-dimensions-{}.arw", std::process::id()));
        std::fs::write(&path, &arw).unwrap();
        assert_eq!(dimensions(&path).unwrap(), (2, 3));
        std::fs::remove_file(path).unwrap();
        let extracted = arw::extract(&mut Cursor::new(arw)).unwrap();
        let reader = ImageReader::new(Cursor::new(extracted.bytes))
            .with_guessed_format()
            .unwrap();
        let prepared = prepare_with_orientation(
            reader.into_decoder().unwrap(),
            10,
            10,
            extracted.orientation,
        )
        .unwrap();
        assert_eq!((prepared.width, prepared.height), (2, 3));
        assert_eq!(
            decode_png(&prepared.payload).into_rgb8().into_raw(),
            expected_pixels
        );
    }

    #[test]
    fn dimensions_match_oriented_jpeg_and_png() {
        let path = std::env::temp_dir().join(format!("jpg-dimensions-{}.jpg", std::process::id()));
        for orientation in 1..=8 {
            std::fs::write(&path, jpeg_with_orientation(3, 2, orientation)).unwrap();
            let expected = if orientation >= 5 { (2, 3) } else { (3, 2) };
            assert_eq!(dimensions(&path).unwrap(), expected);
        }
        std::fs::write(&path, png(2, 1, &[32, 192], ColorType::L8)).unwrap();
        assert_eq!(dimensions(&path).unwrap(), (2, 1));
        std::fs::write(&path, b"not an image").unwrap();
        assert!(dimensions(&path).is_err());
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn applies_exif_orientation_and_resizes_to_cell_pixels() {
        let jpeg = jpeg_with_orientation(3, 2, 6);
        let prepared = decode_test_jpeg(&jpeg, 10, 10);
        assert_eq!((prepared.width, prepared.height), (2, 3));
        assert_eq!(
            decode_png(&prepared.payload).into_rgb8().into_raw().len(),
            2 * 3 * 3
        );
        let mut terminal = Vec::new();
        emit_kitty(&mut terminal, &prepared, 0, 0).unwrap();
        let (header, payload) = parse_protocol(&terminal);
        assert!(header.contains("s=2,v=3"));
        assert_eq!(decode_png(&payload).into_rgb8().into_raw().len(), 2 * 3 * 3);

        let smaller = decode_test_jpeg(&jpeg, 1, 2);
        assert_eq!((smaller.width, smaller.height), (1, 2));
        assert_eq!(decode_png(&smaller.payload).into_rgb8().into_raw().len(), 6);
    }

    #[test]
    fn emits_cursor_position_and_reassemblable_bounded_packets() {
        let mut state = 0x1234_5678u32;
        let raw = (0..160 * 160 * 3)
            .map(|_| {
                state ^= state << 13;
                state ^= state >> 17;
                state ^= state << 5;
                state as u8
            })
            .collect::<Vec<_>>();
        let payload = png(160, 160, &raw, ColorType::Rgb8);
        let image = PreparedImage {
            width: 160,
            height: 160,
            payload,
            timings: Timings::default(),
        };
        let mut output = Vec::new();
        emit_kitty(&mut output, &image, 7, 2).unwrap();
        assert!(output.starts_with(b"\x1b_Ga=t,f=100,s=160,v=160,i=424242,q=2,m=1;"));
        assert!(output.ends_with(b"\x1b7\x1b[3;8H\x1b_Ga=p,i=424242,p=1,q=2,C=1;\x1b\\\x1b8"));
        assert!(output.ends_with(b"\x1b8"));

        let text = String::from_utf8(output.clone()).unwrap();
        for (index, packet) in text.split("\x1b_G").skip(1).enumerate() {
            let (fields, rest) = packet.split_once(';').unwrap();
            let (chunk, _) = rest.split_once("\x1b\\").unwrap();
            assert!(chunk.len() <= BASE64_CHUNK);
            if fields.starts_with("a=p,") {
                assert!(chunk.is_empty());
                continue;
            }
            assert_eq!(
                fields.ends_with("m=1"),
                (index + 1) * ((BASE64_CHUNK / 4) * 3) < image.payload.len()
            );
        }
        let (header, reassembled_payload) = parse_protocol(&output);
        assert!(header.starts_with("a=t,f=100,s=160,v=160,i=424242,q=2,m=1"));
        assert!(!header.contains("o=z"));
        assert_eq!(reassembled_payload, image.payload);
        assert_eq!(decode_png(&reassembled_payload).into_rgb8().into_raw(), raw);
    }

    #[test]
    fn single_axis_placement_leaves_aspect_ratio_to_the_terminal() {
        for (cells, suffix) in [((3, 0), ",c=3"), ((0, 4), ",r=4"), ((0, 0), "")] {
            let mut output = Vec::new();
            emit_placement(&mut output, 0, 0, 17, Some(cells)).unwrap();
            assert_eq!(
                output,
                format!("\x1b7\x1b[1;1H\x1b_Ga=p,i=17,p=1,q=2,C=1{suffix};\x1b\\\x1b8").as_bytes()
            );
        }
    }

    #[cfg(unix)]
    #[test]
    fn timing_row_reserves_exactly_one_cell_row_without_changing_raw_geometry() {
        let parse = |args: &[&str]| parse_args(args.iter().map(OsString::from)).unwrap();
        let raw = parse(&["image.jpg", "40", "20", "60", "1"]);
        assert_eq!(raw.image_area().unwrap(), Some((20, 1)));
        let mut native = parse(&["--lf-id", "17", "image.jpg", "40", "20", "60", "1"]);
        assert_eq!(native.image_area().unwrap(), Some((19, 2)));
        assert_eq!(fit_dimensions(800, 1000, 400, 19 * 20), (304, 380));
        native.height_cells = 1;
        assert_eq!(native.image_area().unwrap(), None);
        native.height_cells = 2;
        assert_eq!(native.image_area().unwrap(), Some((1, 2)));
        native.y = usize::MAX;
        assert!(native.image_area().is_err());
    }

    #[test]
    fn timing_line_uses_readable_labels_sorted_by_cost_in_one_ascii_row() {
        let ms = Duration::from_millis;
        let timings = Timings {
            read: ms(1),
            decode: ms(2),
            orient: ms(3),
            resize: ms(4),
            compress: ms(5),
            encode: ms(6),
            stage_file: ms(2),
            notify: ms(1),
            lf_wait: ms(8),
            total: ms(32),
            input_bytes: 1024 * 1024,
            wire_bytes: 2 * 1024 * 1024,
        };
        let line = timings.line(400, 300);
        assert_eq!(line, "total=32ms lf-wait=8 protocol=6 compress=5 resize=4 orientation=3 decode=2 file=2 read=1 notify=1 1.0MiB>2.0MiB 400x300");
        assert!(line
            .bytes()
            .all(|byte| byte.is_ascii_graphic() || byte == b' '));
        assert_eq!(byte_size(128), "128B");
        assert_eq!(byte_size(1025), "2KiB");
        assert_eq!(byte_size(1024 * 1024), "1.0MiB");
    }

    #[test]
    fn path_preparation_records_actual_input_and_nonoverlapping_stage_timings() {
        let path = std::env::temp_dir().join(format!("jpg-timing-{}.png", std::process::id()));
        let bytes = png(2, 1, &[255, 0, 0, 0, 0, 0, 255, 255], ColorType::Rgba8);
        std::fs::write(&path, &bytes).unwrap();
        let started = Instant::now();
        let result = prepare_path(&path, 1, 1);
        std::fs::remove_file(path).unwrap();
        let prepared = result.unwrap();
        let timings = prepared.timings;
        assert_eq!(timings.input_bytes, bytes.len());
        assert!(
            timings.read + timings.decode + timings.orient + timings.resize + timings.compress
                <= started.elapsed()
        );
        assert_eq!((prepared.width, prepared.height), (1, 1));
    }

    #[cfg(unix)]
    #[test]
    fn validates_optional_lf_client_id_without_changing_legacy_arguments() {
        let legacy = parse_args(
            ["file.jpg", "2", "3", "4", "5"]
                .map(OsString::from)
                .into_iter(),
        )
        .unwrap();
        assert_eq!(legacy.lf_id, None);
        assert_eq!(
            (legacy.width_cells, legacy.height_cells, legacy.x, legacy.y),
            (2, 3, 4, 5)
        );

        let synchronized = parse_args(
            ["--lf-id", "4294967295", "file.jpg", "2", "3", "4", "5"]
                .map(OsString::from)
                .into_iter(),
        )
        .unwrap();
        assert_eq!(synchronized.lf_id, Some(u32::MAX));
        for invalid in ["-1", "4294967296", "1;quit", "1\\n"] {
            assert!(parse_args(
                ["--lf-id", invalid, "file.jpg", "2", "3", "4", "5"]
                    .map(OsString::from)
                    .into_iter()
            )
            .is_err());
        }
        assert!(parse_args(["--lf-id"].map(OsString::from).into_iter()).is_err());
    }

    #[cfg(unix)]
    #[test]
    fn cleanup_commands_accept_only_one_numeric_client_id() {
        let parse = |args: &[&str]| {
            parse_control_args(&args.iter().map(OsString::from).collect::<Vec<_>>())
        };
        assert_eq!(parse(&["--lf-clear", "17"]).unwrap(), Some((true, 17)));
        assert_eq!(parse(&["--lf-forget", "17"]).unwrap(), Some((false, 17)));
        assert_eq!(parse(&["file.jpg", "1", "1", "0", "0"]).unwrap(), None);
        for flag in ["--lf-clear", "--lf-forget"] {
            assert!(parse(&[flag]).is_err());
            assert!(parse(&[flag, "17", "extra"]).is_err());
            for id in ["", "-1", "1;quit", "4294967296"] {
                assert!(parse(&[flag, id]).is_err());
            }
        }
    }

    #[cfg(unix)]
    #[test]
    fn validates_cli_and_cell_pixel_override() {
        assert!(parse_args(
            ["file.jpg", "0", "2", "0", "0"]
                .map(OsString::from)
                .into_iter()
        )
        .is_err());
        assert!(parse_args(["file.jpg", "2"].map(OsString::from).into_iter()).is_err());
        assert!(parse_args(
            ["file.jpg", "wide", "2", "0", "0"]
                .map(OsString::from)
                .into_iter()
        )
        .is_err());
        assert_eq!(parse_cell_pixels("11x22").unwrap(), (11, 22));
        assert!(parse_cell_pixels("0x22").is_err());
        assert!(parse_cell_pixels("11").is_err());
    }

    #[test]
    fn bounds_encoded_reads_before_decoder_construction() {
        assert!(read_bounded(io::repeat(0xff), 128).is_err());
        assert_eq!(read_bounded(Cursor::new(b"jpeg"), 4).unwrap(), b"jpeg");
    }

    #[test]
    fn rejects_non_jpeg_content() {
        let reader = ImageReader::new(Cursor::new(b"not a jpeg".to_vec()))
            .with_guessed_format()
            .unwrap();
        assert_ne!(reader.format(), Some(ImageFormat::Jpeg));
        assert!(reader.into_decoder().is_err());
    }
}
