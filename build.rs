use std::{env, path::{Path, PathBuf}, process::Command};

fn run(command: &mut Command) {
    assert!(command.status().expect("could not run macOS build tools").success(),
            "native build failed: {command:?}");
}

fn main() {
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let arch = match env::var("CARGO_CFG_TARGET_ARCH").unwrap().as_str() {
        "aarch64" => "arm64",
        "x86_64" => "x86_64",
        arch => panic!("unsupported Mac architecture: {arch}"),
    };
    let mut objects = Vec::new();
    for source in ["native/counters.c", "native/processes.c", "native/temperature.c", "native/menu.m",
                   "native/performance.m"] {
        let object = out.join(Path::new(source).file_name().unwrap()).with_extension("o");
        let mut cc = Command::new("xcrun");
        cc.args(["clang", "-arch", arch, "-mmacosx-version-min=11.0", "-Wall", "-Wextra", "-O2"]);
        if source.ends_with(".m") {
            cc.arg("-fobjc-arc");
        }
        run(cc.args(["-c", source, "-o"]).arg(&object));
        objects.push(object);
        println!("cargo:rerun-if-changed={source}");
    }
    run(Command::new("xcrun").args(["ar", "rcs"]).arg(out.join("libpulse_native.a")).args(objects));
    println!("cargo:rerun-if-changed=native/pulse.h");
    println!("cargo:rerun-if-changed=native/performance.h");
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=pulse_native");
    println!("cargo:rustc-link-lib=framework=AppKit");
    println!("cargo:rustc-link-lib=framework=Foundation");
    println!("cargo:rustc-link-lib=framework=IOKit");
}
