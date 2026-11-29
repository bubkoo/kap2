use std::{env, path::PathBuf, process::Command};

fn main() {
    let sources = [
        "native/Appearance.swift",
        "native/AppOptions.swift",
        "native/WindowTitle.swift",
        "native/ExternalTool.swift",
        "native/KapPlugins.swift",
        "native/KapPluginPreferences.swift",
        "native/CaptureTarget.swift",
        "native/AreaGeometry.swift",
        "native/RegionPicker.swift",
        "native/WindowPicker.swift",
        "native/WindowActivation.swift",
        "native/MediaInputs.swift",
        "native/MediaSourcePicker.swift",
        "native/MediaCapture.swift",
        "native/ScreenRecordingWriter.swift",
        "native/RecordingShortcut.swift",
        "native/PermissionHelpPanel.swift",
        "native/Recorder.swift",
        "native/RecorderMenu.swift",
        "native/RecordingJoin.swift",
        "native/Editor.swift",
        "native/ExportResultView.swift",
        "native/ExportHistory.swift",
        "native/RecordingLibrary.swift",
        "native/RecordingRecovery.swift",
        "native/RecoveryWindow.swift",
        "native/LibraryWindow.swift",
        "native/VideoPreview.swift",
        "native/VideoTimecode.swift",
        "native/VideoExport.swift",
    ];
    for source in sources {
        println!("cargo:rerun-if-changed={source}");
    }

    let out = PathBuf::from(env::var_os("OUT_DIR").expect("Cargo output directory"));
    let archive = out.join("libkap2_capture.a");
    let architecture = match env::var("CARGO_CFG_TARGET_ARCH").as_deref() {
        Ok("aarch64") => "arm64",
        Ok("x86_64") => "x86_64",
        _ => panic!("unsupported macOS build architecture"),
    };
    let status = Command::new("xcrun")
        .args([
            "swiftc",
            "-swift-version",
            "6",
            "-parse-as-library",
            "-emit-library",
            "-static",
        ])
        .args(["-target", &format!("{architecture}-apple-macosx15.0")])
        .args(["-module-name", "Kap2Capture", "-O", "-o"])
        .arg(archive)
        .args(sources)
        .status()
        .expect("run Swift compiler");
    assert!(status.success(), "could not compile Kap2 native capture");

    let output = Command::new("xcrun")
        .args(["--sdk", "macosx", "--show-sdk-path"])
        .output()
        .expect("locate macOS SDK");
    assert!(output.status.success(), "could not locate macOS SDK");
    let sdk = String::from_utf8(output.stdout).expect("macOS SDK path");
    println!(
        "cargo:rustc-link-search=native={}/usr/lib/swift",
        sdk.trim()
    );
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=kap2_capture");
    tauri_build::build();
}
