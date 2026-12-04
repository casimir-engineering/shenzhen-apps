//! Compiles the macOS glue (`src/macos/glue.m`, Objective-C with ARC) and links the frameworks it calls. Nothing is
//! built for any other target.

fn main() {
    println!("cargo:rerun-if-changed=src/macos/glue.m");
    println!("cargo:rerun-if-changed=src/macos/glue.h");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        return;
    }
    cc::Build::new()
        .file("src/macos/glue.m")
        .flag("-fobjc-arc")
        .flag("-fblocks")
        .flag("-Wall")
        .flag("-Wextra")
        .warnings_into_errors(true)
        .compile("szfriends_mac_glue");
    for framework in ["Foundation", "Security", "IOKit", "Network", "LocalAuthentication", "CoreFoundation"] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
}
