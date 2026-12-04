#![cfg(feature = "pdf-spike")]

use image::GenericImageView;
use jpg_preview::pdf::rasterize;
use std::path::{Path, PathBuf};

fn fixture() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/pages.pdf")
}

#[test]
fn pages_are_one_based_and_render_independently() {
    for (number, expected) in [(1, [255, 0, 0, 255]), (2, [0, 0, 255, 255])] {
        let page = rasterize(&fixture(), number).unwrap();
        assert_eq!(page.page_count, 4);
        assert_eq!(page.image.dimensions(), (1600, 800));
        assert_eq!(page.image.get_pixel(20, 20).0, expected);
        // The standard Helvetica font must render without system fonts.
        let text = image::imageops::crop_imm(&page.image, 100, 300, 1000, 120);
        assert!(text.pixels().any(|(_, _, p)| p.0 == [255, 255, 255, 255]));
        assert!(page.image.pixels().all(|p| p.0[3] == 255));
    }
}

#[test]
fn rotation_and_crop_are_respected_and_raster_is_bounded() {
    let rotated = rasterize(&fixture(), 3).unwrap();
    assert_eq!(rotated.image.dimensions(), (800, 1600));
    let cropped = rasterize(&fixture(), 4).unwrap();
    assert_eq!(cropped.image.dimensions(), (1600, 1600));
}

#[test]
fn extremely_narrow_pages_keep_at_least_one_pixel_per_axis() {
    let page = rasterize(&fixture().with_file_name("narrow.pdf"), 1).unwrap();
    assert_eq!(page.image.dimensions(), (1, 1600));
}

#[test]
fn scanned_jpeg_alpha_and_white_background_render_without_external_tools() {
    let path = fixture().with_file_name("scan-alpha.pdf");
    let page = rasterize(&path, 1).unwrap();
    assert_eq!(page.page_count, 1);
    assert_eq!(page.image.dimensions(), (1600, 1600));
    assert_eq!(page.image.get_pixel(20, 20).0, [255, 255, 255, 255]);
    let left = page.image.get_pixel(400, 800).0;
    let right = page.image.get_pixel(1200, 800).0;
    assert!(left[0] < 5 && left[1].abs_diff(128) < 5 && left[2] < 5);
    assert!(right[0] < 5 && right[1].abs_diff(64) < 5 && right[2] < 5);
    assert!(page.image.pixels().all(|p| p.0[3] == 255));
}

#[test]
fn invalid_pages_and_non_pdf_inputs_return_errors() {
    for number in [0, 5, usize::MAX] {
        assert!(rasterize(&fixture(), number).is_err());
    }
    let not_pdf = Path::new(env!("CARGO_MANIFEST_DIR")).join("Cargo.toml");
    assert!(rasterize(&not_pdf, 1).is_err());
    assert!(rasterize(Path::new("/no-such-preview.pdf"), 1).is_err());
}
