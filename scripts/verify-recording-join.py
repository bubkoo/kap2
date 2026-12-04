"""Check recording joins on macOS with Swift, ffmpeg and ffprobe installed."""

import json
import math
import platform
from pathlib import Path
import struct
import subprocess
import tempfile


def run(*args):
    return subprocess.check_output(args)


def encode(path, *inputs):
    run("ffmpeg", "-v", "error", "-nostdin", "-y", *inputs,
        "-c:v", "libx264", "-c:a", "aac", str(path))


def sound_spans(path, frequency):
    raw = run("ffmpeg", "-v", "error", "-nostdin", "-i", str(path),
              "-map", "0:a:0", "-ar", "8000", "-ac", "1",
              "-af", "aresample=async=1:first_pts=0", "-f", "s16le", "-")
    samples = struct.unpack(f"<{len(raw) // 2}h", raw)
    cosine = [math.cos(i * 2 * math.pi * frequency / 8000) for i in range(80)]
    sine = [math.sin(i * 2 * math.pi * frequency / 8000) for i in range(80)]
    spans = []
    for offset in range(0, len(samples), 80):
        block = samples[offset:offset + 80]
        real = sum(sample * weight for sample, weight in zip(block, cosine))
        imaginary = sum(sample * weight for sample, weight in zip(block, sine))
        amplitude = math.hypot(real, imaginary) * 2 / len(block)
        if amplitude < 1000:
            continue
        time = offset / 8000
        if spans and time - spans[-1][1] < 0.015:
            spans[-1][1] = time
        else:
            spans.append([time, time])
    assert abs(len(samples) / 8000 - 3) < 0.04, (path.name, frequency, len(samples) / 8000)
    return spans


def verify(path, channels, expected):
    metadata = json.loads(run("ffprobe", "-v", "error", "-show_entries",
                              "format=duration:stream=codec_type,nb_frames", "-of", "json", str(path)))
    assert abs(float(metadata["format"]["duration"]) - 3) < 0.02, metadata
    video = [track for track in metadata["streams"] if track["codec_type"] == "video"]
    audio = [track for track in metadata["streams"] if track["codec_type"] == "audio"]
    assert len(video) == 1 and len(audio) == bool(expected), metadata
    assert int(video[0]["nb_frames"]) == 90, metadata
    run("ffmpeg", "-v", "error", "-xerror", "-nostdin", "-i", str(path),
        "-fps_mode", "passthrough", "-enc_time_base:v", "1/60000", "-f", "null", "-")
    packets = json.loads(run("ffprobe", "-v", "error", "-select_streams", "v:0", "-show_packets",
                             "-show_entries", "packet=dts", "-of", "json", str(path)))["packets"]
    timestamps = [int(packet["dts"]) for packet in packets]
    assert all(b > a for a, b in zip(timestamps, timestamps[1:])), "Video timestamps moved backwards"
    for time, channel in zip([0.5, 1.5, 2.5], channels):
        rgb = run("ffmpeg", "-v", "error", "-nostdin", "-ss", str(time), "-i", str(path),
                  "-frames:v", "1", "-vf", "scale=1:1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-")
        assert rgb[channel] == max(rgb), (time, tuple(rgb))
    for frequency, targets in expected.items():
        actual = sound_spans(path, frequency)
        assert len(actual) == len(targets), (path.name, frequency, actual, targets)
        for (start, end), (wanted_start, wanted_end) in zip(actual, targets):
            assert abs(start - wanted_start) < 0.03 and abs(end + 0.01 - wanted_end) < 0.03, (
                path.name, frequency, actual, targets)
    print(f"PASS {path.name}, 3 seconds, monotonic video timestamps, audio markers within 30 ms")


with tempfile.TemporaryDirectory(prefix="kap2-join-") as directory:
    work = Path(directory)
    root = Path(__file__).resolve().parents[1]
    probe = work / "Probe.swift"
    probe.write_text('''
import Foundation
@main struct Probe {
    @MainActor static func main() async throws {
        let urls = CommandLine.arguments.dropFirst().map { URL(filePath: $0) }
        try await RecordingJoin.write(Array(urls.dropLast()), to: urls.last!)
    }
}
''')
    binary = work / "probe"
    run("node", str(root / "scripts/localizations.mjs"), "--output", str(work))
    run("xcrun", "swiftc", "-swift-version", "6", "-target", f"{platform.machine()}-apple-macosx15.0",
        str(root / "src-tauri/native/Localization.swift"), str(root / "src-tauri/native/SettingsStore.swift"),
        str(root / "src-tauri/native/RecordingShortcut.swift"), str(root / "src-tauri/native/RecordingJoin.swift"),
        str(probe), "-o", str(binary))

    first = work / "first.mp4"
    encode(first, "-f", "lavfi", "-i", "color=red:s=320x180:r=30:d=1",
           "-f", "lavfi", "-i", r"aevalsrc=if(between(t\,0.2\,0.28)\,0.4*sin(2*PI*500*t)\,0):s=48000:d=1",
           "-f", "lavfi", "-i", r"aevalsrc=if(between(t\,0.45\,0.53)\,0.4*sin(2*PI*1300*t)\,0):s=48000:d=1",
           "-map", "0:v", "-map", "1:a", "-map", "2:a")
    delayed = work / "delayed.mp4"
    encode(delayed, "-f", "lavfi", "-i", "color=blue:s=320x180:r=30:d=1",
           "-itsoffset", "0.2", "-f", "lavfi", "-i", "sine=f=900:d=0.7:r=48000",
           "-map", "0:v", "-map", "1:a")
    silent = work / "silent.mp4"
    encode(silent, "-f", "lavfi", "-i", "color=green:s=320x180:r=30:d=1")

    for middle in [delayed, silent]:
        destination = work / f"joined-{middle.name}"
        run(str(binary), str(first), str(middle), str(first), str(destination))
        expected = {500: [(0.2, 0.28), (2.2, 2.28)], 1300: [(0.45, 0.53), (2.45, 2.53)]}
        if middle == delayed:
            expected[900] = [(1.2, 1.9)]
        verify(destination, [0, 2 if middle == delayed else 1, 0], expected)
    destination = work / "joined-silent-only.mp4"
    run(str(binary), str(silent), str(silent), str(silent), str(destination))
    verify(destination, [1, 1, 1], {})
