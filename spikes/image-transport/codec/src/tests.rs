use super::*;
use base64::{engine::general_purpose::STANDARD, Engine};

#[test]
fn all_candidates_round_trip_rgb_and_rgba_across_mtpng_chunks() -> Result<()> {
    for source_has_alpha in [false, true] {
        // Enough rows and bytes for at least four mtpng chunks at its default 256 KiB.
        let rgba = RgbaImage::from_fn(640, 600, |x, y| {
            image::Rgba([
                (x ^ y) as u8,
                (x * 13 + y * 17) as u8,
                (y * 3) as u8,
                if source_has_alpha { (x + y) as u8 } else { 255 },
            ])
        });
        let raster = Raster::new(rgba, source_has_alpha);
        for (name, codec, threads) in candidates(&raster) {
            let pool = if matches!(codec, Codec::MtPng) {
                Some(ThreadPoolBuilder::new().num_threads(threads).build()?)
            } else {
                None
            };
            let payload = codec.encode(&raster, pool.as_ref())?;
            let decoded = codec.decode(&payload)?;
            assert!(
                decoded.matches(&raster, codec.layout(&raster)),
                "{name} ({threads} threads, alpha={source_has_alpha})"
            );
        }
    }
    Ok(())
}

#[test]
fn wire_lengths_match_materialized_kitty_packets() {
    for (codec, keys) in [
        (Codec::MtPng, "f=100"),
        (Codec::Raw(Layout::Rgb), "f=24"),
        (Codec::Raw(Layout::Rgba), "f=32"),
        (Codec::Zlib(Layout::Rgb), "f=24,o=z"),
        (Codec::Zlib(Layout::Rgba), "f=32,o=z"),
    ] {
        for len in [0, 1, 2, 3, 3071, 3072, 3073, 6144, 6145] {
            let payload = vec![42; len];
            let encoded = STANDARD.encode(payload);
            let mut packets = Vec::new();
            let mut chunks = encoded.as_bytes().chunks(4096).peekable();
            let mut first = true;
            while let Some(chunk) = chunks.next() {
                let more = usize::from(chunks.peek().is_some());
                if first {
                    write!(packets, "\x1b_Ga=t,{keys},s=123,v=9,i=424242,q=2,m={more};").unwrap();
                    first = false;
                } else {
                    write!(packets, "\x1b_Gm={more};").unwrap();
                }
                packets.extend_from_slice(chunk);
                packets.extend_from_slice(b"\x1b\\");
            }
            assert_eq!(
                codec.upload_bytes((123, 9), len),
                (encoded.len(), packets.len())
            );
        }
    }
}

#[test]
fn medians_handle_even_and_odd_counts() {
    assert_eq!(median_ms(&mut [8, 2].map(Duration::from_millis)), 5.);
    assert_eq!(median_ms(&mut [8, 2, 4].map(Duration::from_millis)), 4.);
}
