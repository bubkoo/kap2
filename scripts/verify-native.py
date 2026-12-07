"""Run the native regressions with isolated media and history fixtures."""

import argparse
import errno
import os
import platform
import plistlib
import shlex
import shutil
import struct
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

from native_sources import native_sources


ROOT = Path(__file__).resolve().parents[1]


def run(*command, env=None, timeout=None):
    print(f"+ {shlex.join([str(arg) for arg in command])}", flush=True)
    subprocess.run(command, cwd=ROOT, env=env, check=True, timeout=timeout)


def run_swift_check(work, name, *sources):
    binary = work / name
    run("xcrun", "swiftc", "-swift-version", "6", "-target", "arm64-apple-macosx15.0",
        *native_sources(*sources),
        f"scripts/{name}.swift", "-o", binary)
    run(binary, work)
    return binary


def verify_nested_localization(work):
    probe = work / "localization-probe"
    shutil.copytree(ROOT / "src/locales", probe / "src/locales")
    for path in ("scripts/localizations.mjs", "src-tauri/resources/kap-plugin-host.cjs"):
        (probe / path).parent.mkdir(parents=True)
        shutil.copyfile(ROOT / path, probe / path)
    nested = probe / "src-tauri/native/Feature/Probe.swift"
    nested.parent.mkdir(parents=True)
    nested.write_text('let missing = L10n.text("kap2.test.missing")\n')
    result = subprocess.run(["node", probe / "scripts/localizations.mjs", "--check"],
                            capture_output=True, text=True, timeout=10)
    if not result.returncode or "Feature/Probe.swift: unknown message kap2.test.missing" not in result.stderr:
        raise RuntimeError(f"Nested Swift localization was not rejected.\n{result.stdout}{result.stderr}")
    print("PASS nested native Swift files are checked for unknown localization keys")


def verify_av1_fallback(work, exporter):
    shadow = work / "ffmpeg-without-av1"
    shadow.mkdir()
    ffmpeg = shadow / "ffmpeg"
    ffmpeg.write_text('#!/bin/sh\nprintf "Encoders:\\n V..... libvpx-vp9 VP9\\n"\n')
    ffmpeg.chmod(0o700)
    path = os.pathsep.join((str(shadow), os.environ.get("PATH", "")))
    run(exporter, work, "--av1-fallback", env=dict(os.environ, PATH=path))
    run("ffmpeg", "-v", "error", "-xerror", "-nostdin", "-i", work / "av1-fallback.mp4", "-f", "null", "-")


def verify_ffmpeg_launch_fallback(work, exporter):
    shadow = work / "ffmpeg-with-unsupported-cpu"
    shadow.mkdir()
    ffmpeg = shadow / "ffmpeg"
    # A PowerPC Mach-O triggers EBADARCH even when Rosetta can run Intel executables.
    ffmpeg.write_bytes(struct.pack("<IiiIIIII", 0xFEEDFACF, 0x01000012, 0, 2, 0, 0, 0, 0))
    ffmpeg.chmod(0o700)
    try:
        subprocess.run([ffmpeg, "-version"], check=True)
    except OSError as error:
        if error.errno != errno.EBADARCH:
            raise
    else:
        raise RuntimeError("The incompatible FFmpeg fixture unexpectedly launched")

    path = os.pathsep.join((str(shadow), os.environ.get("PATH", "")))
    run(exporter, work, "--ffmpeg-launch-fallback", env=dict(os.environ, PATH=path))
    for name in ("fallback.webm", "fallback.apng"):
        run("ffmpeg", "-v", "error", "-xerror", "-nostdin", "-i", work / name, "-f", "null", "-")


def verify_multitrack_audio_export(work, exporter):
    run("ffmpeg", "-v", "error", "-nostdin", "-i", work / "fixture.mp4",
        "-f", "lavfi", "-i", "sine=frequency=1370:sample_rate=48000",
        "-map", "0:v:0", "-map", "0:a:0", "-map", "1:a:0",
        "-t", "1", "-c:v", "copy", "-c:a", "aac", work / "multi-audio.mp4")
    run(exporter, work, "--multi-audio")

    for format, extension in (("av1", "mp4"), ("webm", "webm")):
        for mute in (False, True):
            suffix = "-muted" if mute else ""
            output = work / f"multi-audio-{format}{suffix}.{extension}"
            streams = subprocess.check_output(
                ["ffprobe", "-v", "error", "-select_streams", "a", "-show_entries", "stream=index",
                 "-of", "csv=p=0", output], text=True, timeout=15,
            ).splitlines()
            assert len(streams) == 2, (output.name, streams)
            for index in streams:
                pcm = subprocess.check_output(
                    ["ffmpeg", "-v", "error", "-xerror", "-nostdin", "-i", output,
                     "-map", f"0:{index}", "-f", "s16le", "-"], timeout=15,
                )
                assert pcm and any(pcm) != mute, (output.name, index)
    print("PASS AV1 and WebM retained both audio tracks and muted both on request")


def verify_window_flow(work, fixture):
    portrait = work / "portrait.mp4"
    run("ffmpeg", "-v", "error", "-nostdin", "-i", fixture, "-vf",
        "transpose=clock,colorchannelmixer=rr=0.15:gg=0.35:br=0.45:bg=0.45:bb=0.75", "-c:v", "libx264",
        "-preset", "ultrafast", "-c:a", "copy", portrait)
    verifier = work / "verify-window-flow"
    native = [file.relative_to(ROOT) for file in native_sources()]
    run("xcrun", "swiftc", "-swift-version", "6", "-target", "arm64-apple-macosx15.0",
        "-parse-as-library", *native, "src-tauri/control/ControlProtocol.swift",
        "src-tauri/control/ControlSocket.swift", "scripts/verify-window-flow.swift", "-o", verifier)

    attempts = 3
    for attempt in range(1, attempts + 1):
        directory = work / f"desktop-{attempt}"
        app = directory / "Kap2 Window Check.app"
        binary = app / "Contents" / "MacOS" / verifier.name
        binary.parent.mkdir(parents=True)
        profile = directory / "home"
        profile.mkdir()
        movie = Path(shutil.copy2(fixture, directory))
        portrait_movie = Path(shutil.copy2(portrait, directory))
        (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": binary.name,
            "CFBundleIdentifier": f"com.bubkoo.kap2.qa.{work.name.replace('_', '-')}.{attempt}",
            "CFBundleName": "Kap2 Window Check",
            "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1",
            "LSEnvironment": {"CFFIXED_USER_HOME": str(profile)},
            "LSUIElement": True,
        }))
        shutil.copy2(verifier, binary)
        run("codesign", "--sign", "-", app)
        try:
            run(binary, profile, movie, portrait_movie, env=dict(os.environ, CFFIXED_USER_HOME=str(profile)), timeout=35)
            return
        except subprocess.CalledProcessError as error:
            # The window check reports EX_TEMPFAIL only for observed foreground loss.
            if error.returncode != os.EX_TEMPFAIL or attempt == attempts:
                raise
            print(f"Desktop focus was interrupted. Re-running the window check ({attempt + 1}/{attempts}).", flush=True)


def run_state_tests(fixture, test_filter=None):
    developer = os.environ.get("DEVELOPER_DIR") or subprocess.check_output(
        ["xcode-select", "-p"], text=True,
    ).strip()
    arguments = ["xcrun", "swift", "test", "--package-path", "src-tauri", "--disable-xctest"]
    developer_path = Path(developer)
    if developer_path.name == "CommandLineTools":
        frameworks = str(developer_path / "Library/Developer/Frameworks")
        macros = str(developer_path / "usr/lib/swift/host/plugins/testing")
        # CLT 26.2 supplies Testing and its macros outside the default paths.
        # Its Foundation cross-import overlay has no Swift module.
        arguments += [
            "-Xswiftc", "-F", "-Xswiftc", frameworks,
            "-Xswiftc", "-plugin-path", "-Xswiftc", macros,
            "-Xswiftc", "-Xfrontend", "-Xswiftc", "-disable-cross-import-overlays",
            "-Xlinker", "-F", "-Xlinker", frameworks,
            "-Xlinker", "-rpath", "-Xlinker", frameworks,
        ]
    if test_filter is not None:
        arguments += ["--filter", test_filter]
    run(*arguments, env=dict(os.environ, KAP2_TEST_MEDIA=str(fixture)))


def verify_media_and_history(work):
    run("ffmpeg", "-v", "error", "-nostdin", "-f", "lavfi", "-i", "testsrc2=s=960x540:r=30",
        "-t", "16", "-c:v", "libx264", "-preset", "ultrafast", "-g", "480", "-keyint_min", "480",
        "-sc_threshold", "0", work / "long-gop.mp4")
    run("python3", "scripts/verify-recording-recovery.py")
    run("python3", "scripts/verify-recording-join.py")
    settings_sources = ("Localization", "SettingsStore", "RecordingShortcut")
    run_swift_check(work, "verify-history", *settings_sources, "RecordingLibrary")
    exporter = run_swift_check(work, "verify-export", *settings_sources, "VideoExport", "VideoPreview", "ExternalTool")
    verify_av1_fallback(work, exporter)
    verify_ffmpeg_launch_fallback(work, exporter)
    verify_multitrack_audio_export(work, exporter)
    run("python3", "scripts/verify-export-output.py", work / "cropped.mp4")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture-out", type=Path, metavar="FILE",
                        help="Save the generated MP4 for the CI installer check.")
    parser.add_argument("--desktop-windows", action="store_true",
                        help="Also verify reopen and file-open events on the active Mac desktop.")
    parser.add_argument("--swift-filter", metavar="REGEX",
                        help="Run matching Swift tests and skip the standalone media and history checks.")
    args = parser.parse_args()
    if (platform.system(), platform.machine()) != ("Darwin", "arm64"):
        parser.error("Native regressions require Apple Silicon macOS.")
    missing = [tool for tool in ("xcrun", "node", "ffmpeg", "ffprobe") if not shutil.which(tool)]
    if missing:
        parser.error(f"Missing required tools: {', '.join(missing)}")

    with TemporaryDirectory(prefix="kap2-native-") as directory:
        work = Path(directory)
        profile = work / "native-test-home"
        profile.mkdir()
        os.environ["CFFIXED_USER_HOME"] = str(profile)
        if args.swift_filter is None:
            verify_nested_localization(work)
        fixture = work / "fixture.mp4"
        run("ffmpeg", "-v", "error", "-nostdin", "-f", "lavfi", "-i", "testsrc2=s=960x540:r=30",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
            "-t", "8", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", fixture)
        run("node", "scripts/localizations.mjs", "--output", work)
        run_state_tests(fixture, args.swift_filter)
        if args.swift_filter is None:
            verify_media_and_history(work)
        if args.desktop_windows:
            verify_window_flow(work, fixture)
        if args.fixture_out:
            with fixture.open("rb") as source, args.fixture_out.open("xb") as destination:
                shutil.copyfileobj(source, destination)


if __name__ == "__main__":
    main()
