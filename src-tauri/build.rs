use std::{
    env,
    path::{Path, PathBuf},
    process::Command,
};

fn main() {
    println!("cargo:rerun-if-env-changed=DEVELOPER_DIR");
    println!("cargo:rerun-if-env-changed=TOOLCHAINS");
    let sources = [
        "native/Localization.swift",
        "native/Appearance.swift",
        "native/AppOptions.swift",
        "native/WindowTitle.swift",
        "native/ExternalTool.swift",
        "native/KapPlugins.swift",
        "native/KapPluginPreferences.swift",
        "native/CaptureTarget.swift",
        "native/AreaGeometry.swift",
        "native/RegionPicker.swift",
        "native/RecordingCountdown.swift",
        "native/WindowPicker.swift",
        "native/WindowActivation.swift",
        "native/MediaInputs.swift",
        "native/MediaSourcePicker.swift",
        "native/MediaCapture.swift",
        "native/ScreenRecordingWriter.swift",
        "native/RecordingShortcut.swift",
        "native/PermissionHelpPanel.swift",
        "native/Recorder.swift",
        "native/RecordingService.swift",
        "native/AgentControl.swift",
        "native/AgentExports.swift",
        "control/ControlProtocol.swift",
        "control/ControlSocket.swift",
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
    let swift_target = format!("{architecture}-apple-macosx15.0");
    let status = Command::new("xcrun")
        .args([
            "swiftc",
            "-swift-version",
            "6",
            "-parse-as-library",
            "-emit-library",
            "-static",
        ])
        .args(["-target", &swift_target])
        .args(["-module-name", "Kap2Capture", "-O", "-o"])
        .arg(archive)
        .args(sources)
        .status()
        .expect("run Swift compiler");
    assert!(status.success(), "could not compile Kap2 native capture");

    let cli_sources = [
        "control/ControlProtocol.swift",
        "control/ControlSocket.swift",
        "control/Kap2CLI.swift",
        "control/Kap2MCP.swift",
        "control/Package.swift",
        "control/Package.resolved",
    ];
    for source in cli_sources {
        println!("cargo:rerun-if-changed={source}");
    }
    let mut swift_build = Command::new("xcrun");
    swift_build
        .args([
            "swift",
            "build",
            "--package-path",
            "control",
            "--scratch-path",
        ])
        .arg(out.join("control-build"))
        .args([
            "--triple",
            &swift_target,
            "-c",
            "release",
            "--product",
            "Kap2Control",
            "--force-resolved-versions",
        ]);
    let status = swift_build
        .status()
        .expect("build the Kap2 control library");
    assert!(status.success(), "could not build the Kap2 control library");
    let control_output = swift_build
        .arg("--show-bin-path")
        .output()
        .expect("locate the Kap2 control library");
    assert!(
        control_output.status.success(),
        "could not locate the Kap2 control library"
    );
    let control_path = String::from_utf8(control_output.stdout).expect("Kap2 control library path");
    println!("cargo:rustc-link-search=native={}", control_path.trim());
    println!("cargo:rustc-link-lib=static=Kap2Control");

    // Swift package dependencies may autolink compatibility archives from the toolchain.
    let output = Command::new("xcrun")
        .args(["--find", "swiftc"])
        .output()
        .expect("locate Swift compiler");
    assert!(output.status.success(), "could not locate Swift compiler");
    let swiftc = String::from_utf8(output.stdout).expect("Swift compiler path");
    let swift_libraries = Path::new(swiftc.trim())
        .parent()
        .and_then(Path::parent)
        .expect("Swift toolchain usr directory")
        .join("lib/swift/macosx");
    println!(
        "cargo:rustc-link-search=native={}",
        swift_libraries.display()
    );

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
