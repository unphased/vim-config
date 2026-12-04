TERMPLEX_ROOT ?= $(HOME)/termplex
export TERMPLEX_ROOT
INPUT ?= ../../jpg-preview/tests/fixtures/pages.pdf
REPEATS ?= 15
PAGE ?=

.PHONY: all test bench audit
all: test

test:
	python3 test_emitter.py
	node --test audit.test.mjs
	cargo test --manifest-path codec/Cargo.toml --locked

bench:
	cargo run --release --locked --manifest-path codec/Cargo.toml -- "$(INPUT)" "$(REPEATS)" $(PAGE)

audit:
	@test -n "$(RAW)" || { echo 'Use make audit RAW=/path/to/export.raw' >&2; exit 1; }
	node audit.mjs "$(RAW)"
