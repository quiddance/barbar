.PHONY: build run test app

build:
	cargo build --release --locked

run:
	cargo run -- run

test:
	cargo fmt --check
	cargo clippy --all-targets --locked -- -D warnings
	cargo test --all-targets --locked
	cargo build --locked
	python3 tests/smoke.py

app: build
	mkdir -p target/Barbar.app/Contents/MacOS
	cp target/release/barbar target/Barbar.app/Contents/MacOS/barbar
	cp native/Info.plist target/Barbar.app/Contents/Info.plist
	codesign --force --sign - target/Barbar.app
