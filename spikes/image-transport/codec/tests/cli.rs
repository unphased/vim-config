use image::{RgbImage, Rgba, RgbaImage};
use std::path::Path;
use std::process::{Command, Output};

fn run(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_image-transport-codec"))
        .args(args)
        .output()
        .unwrap()
}

fn stdout(output: Output) -> String {
    assert!(output.status.success(), "{:?}", output);
    let stderr = String::from_utf8(output.stderr).unwrap();
    assert!(stderr.contains("input_setup_ms="));
    for threads in [1, 2, 4] {
        assert!(stderr.contains(&format!("mtpng threads={threads} pool_setup_ms=")));
    }
    String::from_utf8(output.stdout).unwrap()
}

fn pdf() -> String {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../jpg-preview/tests/fixtures/pages.pdf")
        .display()
        .to_string()
}

#[test]
fn renders_default_and_explicit_pdf_pages() {
    let path = pdf();
    for (args, page) in [(vec![path.as_str(), "1"], 1), (vec![&path, "1", "2"], 2)] {
        let csv = stdout(run(&args));
        assert_eq!(csv.lines().count(), 11);
        assert!(csv.contains(&format!(",{page},1600,800,png_fast_paeth,1,1,")));
        assert!(csv.contains(&format!(",{page},1600,800,mtpng_fast_paeth,4,1,")));
    }
    let rejected = run(&[&path, "1", "0"]);
    assert!(!rejected.status.success());
    assert!(rejected.stdout.is_empty());
}

#[test]
fn transparent_png_excludes_rgb_and_jpeg_includes_it() {
    let dir = std::env::temp_dir();
    let stem = format!("image-transport-codec-{},quoted\"", std::process::id());
    let png = dir.join(format!("{stem}.png"));
    let jpg = dir.join(format!("{stem}.jpg"));
    RgbaImage::from_pixel(7, 11, Rgba([8, 16, 32, 0]))
        .save(&png)
        .unwrap();
    RgbImage::new(7, 11).save(&jpg).unwrap();
    let png_out = run(&[png.to_str().unwrap(), "1"]);
    let jpg_out = run(&[jpg.to_str().unwrap(), "1"]);
    std::fs::remove_file(png).unwrap();
    std::fs::remove_file(jpg).unwrap();

    let csv = stdout(png_out);
    assert_eq!(csv.lines().count(), 9);
    assert!(csv.contains(",,7,11,raw_rgba,1,1,"));
    assert!(!csv.contains(",raw_rgb,"));
    assert!(!csv.contains(",raw_rgb_zlib_fast,"));
    assert!(csv.contains(",quoted\"\".png\",,"));
    let csv = stdout(jpg_out);
    assert_eq!(csv.lines().count(), 11);
    assert!(csv.contains(",,7,11,raw_rgb,1,1,"));
}

#[test]
fn rejects_input_that_cannot_be_represented_without_losing_precision() {
    let path = std::env::temp_dir().join(format!("codec-rgba16-{}.png", std::process::id()));
    image::ImageBuffer::from_pixel(1, 1, Rgba([1_u16, 2, 3, 5]))
        .save(&path)
        .unwrap();
    let result = run(&[path.to_str().unwrap(), "1"]);
    std::fs::remove_file(path).unwrap();
    assert!(!result.status.success());
    assert!(result.stdout.is_empty());
    assert!(String::from_utf8(result.stderr)
        .unwrap()
        .contains("refusing to reduce precision"));
}
