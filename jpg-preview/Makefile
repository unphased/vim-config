.PHONY: all test test-pdf-spike

all: test
	cargo build --release --locked

test:
	cargo test --locked

test-pdf-spike:
	cargo test --locked --features pdf-spike
	cargo build --release --locked --features pdf-spike --example pdf-spike
