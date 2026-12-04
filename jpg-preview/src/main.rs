#[cfg(unix)]
fn main() {
    jpg_preview::cli_main();
}

#[cfg(not(unix))]
fn main() {
    eprintln!("jpg-preview: the lf CLI requires Unix; use the library on this platform");
    std::process::exit(1);
}
