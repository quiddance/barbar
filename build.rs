fn main() {
    println!("cargo:rerun-if-changed=native/bar.m");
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
            .file("native/bar.m")
            .file("native/sensors.m")
            .file("native/desktop.m")
            .file("native/media.m")
            .file("native/system.m")
            .flag("-Wno-unused-parameter")
            .flag("-fobjc-arc")
            .flag("-mmacosx-version-min=13.0")
            .compile("barbar_native");
        for framework in [
            "AppKit",
            "QuartzCore",
            "IOKit",
            "CoreAudio",
            "SystemConfiguration",
            "CoreWLAN",
            "ApplicationServices",
            "CoreMedia",
            "CoreVideo",
            "Carbon",
            "CoreBluetooth",
            "IOBluetooth",
            "CoreLocation",
        ] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
    }
}
