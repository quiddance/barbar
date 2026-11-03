.PHONY: build run test app

build:
	MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --release --locked

run:
	cargo run -- run

test:
	cargo fmt --check
	cargo clippy --all-targets --locked -- -D warnings
	cargo test --all-targets --locked
	python3 tests/native_render.py
	cargo build --locked
	python3 tests/smoke.py

app: build
	mkdir -p target/Barbar.app/Contents/MacOS
	cp target/release/barbar target/Barbar.app/Contents/MacOS/barbar
	cp native/Info.plist target/Barbar.app/Contents/Info.plist
	codesign --force --sign - target/Barbar.app
