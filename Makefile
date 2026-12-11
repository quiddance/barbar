.PHONY: build run test app app-adhoc bundle

build:
	MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --release --locked

run:
	cargo run -- run

test:
	python3 tests/signing.py
	cargo fmt --check
	cargo clippy --all-targets --locked -- -D warnings
	cargo test --all-targets --locked
	python3 tests/native_render.py
	cargo build --locked
	python3 tests/smoke.py

bundle: build
	mkdir -p target/Barbar.app/Contents/MacOS
	mkdir -p target/Barbar.app/Contents/Resources
	cp target/release/barbar target/Barbar.app/Contents/MacOS/barbar
	cp native/Info.plist target/Barbar.app/Contents/Info.plist
	cp native/assets/Barbar.icns target/Barbar.app/Contents/Resources/Barbar.icns
	mkdir -p target/Barbar.app/Contents/Resources/Licenses
	cp licenses/AeroSpace.txt target/Barbar.app/Contents/Resources/Licenses/AeroSpace.txt

app: bundle
	python3 scripts/sign_app.py target/Barbar.app

app-adhoc: bundle
	python3 scripts/sign_app.py --adhoc target/Barbar.app
