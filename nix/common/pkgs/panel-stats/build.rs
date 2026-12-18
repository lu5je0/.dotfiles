use std::{env, process::Command};
fn main() {
    if env::var("CARGO_CFG_TARGET_OS").unwrap() != "macos" {
        return;
    }
    println!("cargo:rerun-if-changed=src/mac");
    for file in ["Bridge", "Sensors"] {
        let object = format!("{}/{file}.o", env::var("OUT_DIR").unwrap());
        let cc = env::var_os("CC").unwrap_or_else(|| "clang".into());
        let status = Command::new(cc)
            .args([
                "-fobjc-arc",
                "-fblocks",
                "-O2",
                "-c",
                &format!("src/mac/{file}.m"),
                "-o",
                &object,
            ])
            .status()
            .unwrap();
        assert!(status.success());
        println!("cargo:rustc-link-arg={object}");
    }
    for framework in ["AppKit", "CoreWLAN", "SystemConfiguration", "IOKit"] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
    println!("cargo:rustc-link-arg=-Wl,-weak-lIOReport");
}
