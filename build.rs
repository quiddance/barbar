fn main() {
    println!("cargo:rerun-if-changed=native/wm.m");
    println!("cargo:rerun-if-changed=native/wm_window_rules.h");
    println!("cargo:rerun-if-changed=native/popover.m");
    println!("cargo:rerun-if-changed=native/popover.h");
    println!("cargo:rerun-if-changed=native/bar.m");
    println!("cargo:rerun-if-changed=native/utilities.m");
    println!("cargo:rerun-if-changed=native/thermal.m");
    println!("cargo:rerun-if-changed=native/thermal.h");
    println!("cargo:rerun-if-changed=native/utilities.h");
    println!("cargo:rerun-if-changed=native/settings.m");
    println!("cargo:rerun-if-changed=native/plugin_settings.m");
    println!("cargo:rerun-if-changed=native/settings.h");
    println!("cargo:rerun-if-changed=native/fonts.h");
    println!("cargo:rerun-if-changed=native/layout_settings.m");
    println!("cargo:rerun-if-changed=native/icon_picker.m");
    println!("cargo:rerun-if-changed=native/sensors.m");
    println!("cargo:rerun-if-changed=native/sensors.h");
    println!("cargo:rerun-if-changed=native/desktop.h");
    println!("cargo:rerun-if-changed=native/desktop.m");
    println!("cargo:rerun-if-changed=native/media.m");
    println!("cargo:rerun-if-changed=native/system.m");
    println!("cargo:rerun-if-changed=native/Info.plist");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        let plist = std::env::current_dir().unwrap().join("native/Info.plist");
        println!(
            "cargo:rustc-link-arg-bin=barbar=-Wl,-sectcreate,__TEXT,__info_plist,{}",
            plist.display()
        );
        cc::Build::new()
            .file("native/wm.m")
            .file("native/popover.m")
            .file("native/bar.m")
            .file("native/utilities.m")
            .file("native/thermal.m")
            .file("native/settings.m")
            .file("native/plugin_settings.m")
            .file("native/layout_settings.m")
            .file("native/icon_picker.m")
            .file("native/sensors.m")
            .file("native/desktop.m")
            .file("native/media.m")
            .file("native/system.m")
            .flag("-Wno-unused-parameter")
            .flag("-fobjc-arc")
            .flag("-mmacosx-version-min=13.0")
            .compile("barbar_native");
        // Rust omits Clang's runtime, which AppKit availability checks need.
        let runtime = cc::Build::new()
            .get_compiler()
            .to_command()
            .arg("--print-runtime-dir")
            .output()
            .expect("locate Clang runtime");
        assert!(runtime.status.success(), "could not locate Clang runtime");
        let runtime_dir = String::from_utf8(runtime.stdout).expect("Clang runtime path is UTF-8");
        println!("cargo:rustc-link-search=native={}", runtime_dir.trim());
        println!("cargo:rustc-link-lib=static=clang_rt.osx");
        for framework in [
            "AppKit",
            "EventKit",
            "QuartzCore",
            "IOKit",
            "CoreAudio",
            "SystemConfiguration",
            "CoreWLAN",
            "ApplicationServices",
            "CoreMedia",
            "CoreVideo",
            "CoreText",
            "Carbon",
            "CoreBluetooth",
            "IOBluetooth",
            "CoreLocation",
        ] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
    }
}
