#![cfg(feature = "pdf-spike")]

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
        assert!(page.image.pixels().any(|p| p.0 == [255, 255, 255, 255]));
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
fn invalid_pages_and_non_pdf_inputs_return_errors() {
    for number in [0, 5, usize::MAX] {
        assert!(rasterize(&fixture(), number).is_err());
    }
    let not_pdf = Path::new(env!("CARGO_MANIFEST_DIR")).join("Cargo.toml");
    assert!(rasterize(&not_pdf, 1).is_err());
    assert!(rasterize(Path::new("/no-such-preview.pdf"), 1).is_err());
}
