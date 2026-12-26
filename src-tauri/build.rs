#[cfg(target_os = "macos")]
fn build_mac_interface() {
    use std::{env, fs, path::PathBuf, process::Command};
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let source = PathBuf::from("src/macos");
    println!("cargo:rerun-if-changed={}", source.display());
    let mut files: Vec<_> = fs::read_dir(&source).unwrap().map(|f| f.unwrap().path())
        .filter(|p| p.extension().is_some_and(|e| e == "swift")).collect();
    files.sort();
    let arch = match env::var("CARGO_CFG_TARGET_ARCH").unwrap().as_str() {
        "aarch64" => "arm64", "x86_64" => "x86_64", other => panic!("Unsupported Mac architecture {other}"),
    };
    let status = Command::new("xcrun").args(["swiftc", "-O", "-swift-version", "5",
        "-parse-as-library", "-emit-library", "-static", "-module-name", "BuilderStudio",
        "-module-cache-path"]).arg(out.join("swift-cache")).arg("-target")
        .arg(format!("{arch}-apple-macosx14.0")).args(&files).arg("-o")
        .arg(out.join("libBuilderStudio.a")).status().expect("Swift compiler");
    assert!(status.success(), "BuilderStudio did not compile");
    let compiler = Command::new("xcrun").args(["--find", "swiftc"]).output().unwrap();
    let compiler = PathBuf::from(String::from_utf8(compiler.stdout).unwrap().trim());
    let swift_lib = compiler.parent().unwrap().join("../lib/swift/macosx");
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-search=native={}", swift_lib.display());
    println!("cargo:rustc-link-search=native=/usr/lib/swift");
    println!("cargo:rustc-link-lib=static=BuilderStudio");
    // SwiftUI availability checks need compiler-rt when rustc links with -nodefaultlibs.
    let runtime = Command::new("xcrun")
        .args(["clang", &format!("--target={arch}-apple-macosx14.0"), "--print-libgcc-file-name"])
        .output().expect("Locate the macOS Clang runtime");
    let runtime = String::from_utf8(runtime.stdout).expect("Clang runtime path");
    let runtime = runtime.trim();
    assert!(std::path::Path::new(runtime).is_file(), "Missing macOS Clang runtime: {runtime}");
    println!("cargo:rustc-link-arg={runtime}");
    println!("cargo:rustc-link-arg=-Wl,-rpath,/usr/lib/swift");
    for framework in ["SwiftUI","AppKit","SceneKit","WebKit","Metal","MetalKit","QuartzCore"] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
}

fn main() {
    println!("cargo:rerun-if-changed=icons/icon.ico");
    #[cfg(target_os = "macos")]
    build_mac_interface();
    tauri_build::build();
}
