//! Export a page for inspection with the existing jpg-preview CLI.
use std::error::Error;
use std::path::Path;
use std::time::Instant;

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    if !(2..=3).contains(&args.len()) {
        return Err("usage: pdf-spike INPUT.pdf OUTPUT.png [PAGE=1]".into());
    }
    let page_number = args
        .get(2)
        .map(|s| s.to_str().ok_or("page must be an integer")?.parse::<usize>().map_err(Into::into))
        .transpose()?
        .unwrap_or(1);
    let start = Instant::now();
    let page = jpg_preview::pdf::rasterize(Path::new(&args[0]), page_number)?;
    let raster = start.elapsed();
    page.image.save_with_format(&args[1], image::ImageFormat::Png)?;
    eprintln!(
        "page={page_number}/{} {}x{} raster={:.1}ms png={:.1}ms",
        page.page_count,
        page.image.width(),
        page.image.height(),
        raster.as_secs_f64() * 1000.0,
        (start.elapsed() - raster).as_secs_f64() * 1000.0,
    );
    Ok(())
}
