//! Opt-in Hayro experiment. Not yet used by the production CLI or dfdu.
//!
//! Bounds limit source bytes and final pixels, not Hayro's internal allocations
//! or execution time. Do not treat this in-process experiment as a PDF sandbox.
use super::{read_bounded, MAX_ENCODED_BYTES};
use hayro::hayro_interpret::util::TransformExt;
use hayro::hayro_syntax::Pdf;
use hayro::kurbo::Affine;
use hayro::vello_cpu::color::palette::css::WHITE;
use hayro::vello_cpu::{Pixmap, RasterizerSettings, RenderContext, Resources, TargetInit};
use hayro::{RenderCache, RenderSettings};
use image::RgbaImage;
use std::error::Error;
use std::fs::File;
use std::path::Path;

pub struct PdfPage {
    pub image: RgbaImage,
    pub page_count: usize,
}

/// Rasterize a one-based page number, capped at 1600 pixels on the longest edge.
/// Embedded PDF fonts and Hayro's bundled standard substitutes need no system setup.
/// This intentionally reparses each call; persistent document/cache reuse can follow
/// when the frontends gain page navigation.
pub fn rasterize(path: &Path, page_number: usize) -> Result<PdfPage, Box<dyn Error>> {
    let index = page_number.checked_sub(1).ok_or("PDF pages start at 1")?;
    let encoded = read_bounded(File::open(path)?, MAX_ENCODED_BYTES)?;
    let pdf = Pdf::new(encoded).map_err(|e| format!("cannot open PDF: {e:?}"))?;
    let page_count = pdf.pages().len();
    let page = pdf
        .pages()
        .get(index)
        .ok_or_else(|| format!("PDF page {page_number} is outside 1..={page_count}"))?;
    let (width, height) = page.render_dimensions();
    if !width.is_finite() || !height.is_finite() || width <= 0.0 || height <= 0.0 {
        return Err("invalid PDF page dimensions".into());
    }
    let scale = 1600.0 / width.max(height);
    let raster_width = (width * scale).clamp(1.0, 1600.0) as u16;
    let raster_height = (height * scale).clamp(1.0, 1600.0) as u16;
    // Set integer bounds ourselves: Hayro's scale-only helper can truncate a
    // nominal one-pixel axis to zero through floating-point rounding.
    let mut context = RenderContext::new(raster_width, raster_height);
    let transform = Affine::scale_non_uniform(
        f64::from(raster_width) / f64::from(width),
        f64::from(raster_height) / f64::from(height),
    ) * page.initial_transform(true).to_kurbo();
    hayro::render_into(
        page,
        &RenderCache::new(),
        &Default::default(),
        &RenderSettings::default(),
        &mut context,
        transform,
    );
    context.flush();
    let mut pixmap = Pixmap::new(raster_width, raster_height);
    context.render_with(
        &mut pixmap,
        &mut Resources::default(),
        RasterizerSettings {
            target_init: TargetInit::Clear(WHITE),
            ..Default::default()
        },
    );
    // White background keeps the result opaque: premultiplied and straight RGBA agree.
    let image = RgbaImage::from_raw(
        u32::from(pixmap.width()),
        u32::from(pixmap.height()),
        pixmap.data_as_u8_slice().to_vec(),
    )
    .ok_or("invalid PDF raster buffer")?;
    Ok(PdfPage { image, page_count })
}
