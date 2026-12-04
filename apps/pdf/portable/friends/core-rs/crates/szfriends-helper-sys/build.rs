//! Compiles the macOS glue (`src/macos/*.m`, Objective-C with ARC) and links the frameworks it calls. Nothing is
//! built for any other target.

fn main() {
    const SOURCES: [&str; 9] = [
        "glue.m",
        "sink.m",
        "connection.m",
        "nearby.m",
        "resolve.m",
        "bluetooth.m",
        "bluetooth_central.m",
        "bluetooth_channel.m",
        "status.m",
    ];
    const HEADERS: [&str; 4] = ["glue.h", "nearby_internal.h", "network_internal.h", "bluetooth_internal.h"];
    for file in SOURCES.iter().chain(&HEADERS) {
        println!("cargo:rerun-if-changed=src/macos/{file}");
    }
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        return;
    }
    cc::Build::new()
        .files(SOURCES.iter().map(|file| format!("src/macos/{file}")))
        .flag("-fobjc-arc")
        .flag("-fblocks")
        .flag("-Wall")
        .flag("-Wextra")
        .warnings_into_errors(true)
        .compile("szfriends_mac_glue");
    for framework in [
        "Foundation",
        "Security",
        "IOKit",
        "Network",
        "LocalAuthentication",
        "CoreFoundation",
        "CoreBluetooth",
        "CoreWLAN",
    ] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
}
