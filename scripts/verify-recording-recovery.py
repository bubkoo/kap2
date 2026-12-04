"""Exercise MP4 and QuickTime segment recovery across interrupted saves."""
import argparse
import json
import math
from pathlib import Path
import select
import struct
import subprocess
import tempfile

REPO = Path(__file__).resolve().parents[1]


def run(*args):
    return subprocess.check_output(args, stderr=subprocess.STDOUT, timeout=120)


def encode(path, color, frequency):
    run('ffmpeg', '-v', 'error', '-nostdin', '-f', 'lavfi', '-i', f'color=c={color}:s=320x180:r=30',
        '-f', 'lavfi', '-i', f'sine=frequency={frequency}:sample_rate=48000', '-t', '1',
        '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-movflags', '+faststart', str(path))


def killed_seed(executable, mode, root, first, second):
    with (root / f'{mode}-stderr.txt').open('w') as stderr:
        process = subprocess.Popen([str(executable), mode, str(root), str(first), str(second)],
                                   stdout=subprocess.PIPE, stderr=stderr, text=True)
        try:
            readable, _, _ = select.select([process.stdout], [], [], 30)
            assert readable, f'{mode} did not reach its crash checkpoint'
            line = process.stdout.readline().strip()
            assert line.startswith('READY '), (mode, line, process.poll())
            process.kill()
            process.wait(timeout=10)
            assert process.returncode < 0
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=10)


def media(path, duration):
    data = json.loads(run('ffprobe', '-v', 'error', '-show_streams', '-show_format', '-of', 'json', str(path)))
    assert abs(float(data['format']['duration']) - duration) < 0.04, data
    assert {s['codec_type'] for s in data['streams']} == {'video', 'audio'}, data
    video = next(s for s in data['streams'] if s['codec_type'] == 'video')
    assert (video['width'], video['height']) == (320, 180)
    run('ffmpeg', '-v', 'error', '-nostdin', '-i', str(path), '-f', 'null', '-')
    packets = json.loads(run('ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_packets',
                             '-show_entries', 'packet=dts_time', '-of', 'json', str(path)))['packets']
    timestamps = [float(p['dts_time']) for p in packets]
    assert all(b > a for a, b in zip(timestamps, timestamps[1:])), timestamps
    return {'file': path.name, 'duration': float(data['format']['duration']),
            'video': video['codec_name'], 'audio': 'aac', 'decoded': True, 'increasing_dts': True}


def check_colors_and_audio(path):
    colors = []
    frequencies = []
    for time in [0.5, 1.5]:
        rgb = run('ffmpeg', '-v', 'error', '-ss', str(time), '-i', str(path), '-frames:v', '1',
                  '-vf', 'scale=1:1', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-')
        colors.append(list(rgb))
        raw = run('ffmpeg', '-v', 'error', '-ss', str(time - 0.1), '-i', str(path), '-t', '0.2',
                  '-vn', '-ar', '8000', '-ac', '1', '-f', 'f32le', '-')
        samples = struct.unpack(f'{len(raw)//4}f', raw)
        strength = {}
        for frequency in [500, 900]:
            real = sum(value * math.cos(n * 2 * math.pi * frequency / 8000) for n, value in enumerate(samples))
            imag = sum(value * math.sin(n * 2 * math.pi * frequency / 8000) for n, value in enumerate(samples))
            strength[frequency] = math.hypot(real, imag)
        frequencies.append(max(strength, key=strength.get))
    assert colors[0][0] > 2 * max(colors[0][1:]), colors
    assert colors[1][2] > 2 * max(colors[1][:2]), colors
    assert frequencies == [500, 900], frequencies
    return {'sampled_rgb': colors, 'sampled_audio_hz': frequencies}


def audio_rms(path, track, time, source_rate):
    raw = run('ffmpeg', '-v', 'error', '-ss', str(time), '-i', str(path), '-t', '0.5',
              '-map', f'0:a:{track}', '-ar', '8000', '-ac', '1', '-f', 'f32le', '-')
    samples = struct.unpack(f'{len(raw)//4}f', raw)
    # A seek can trim one AAC packet at the start of the half-second window.
    assert len(samples) >= 4000 - math.ceil(1024 * 8000 / source_rate), (track, time, len(samples))
    return math.sqrt(sum(value * value for value in samples) / len(samples))


def verify(root):
    run('node', str(REPO / 'scripts/localizations.mjs'), '--output', str(root))
    first, second = root / 'red.mp4', root / 'blue.mov'
    encode(first, 'red', 500)
    encode(second, 'blue', 900)
    executable = root / 'verify-recovery'
    run('xcrun', 'swiftc', '-swift-version', '6', '-target', 'arm64-apple-macosx15.0',
        str(REPO / 'src-tauri/native/Localization.swift'), str(REPO / 'src-tauri/native/SettingsStore.swift'),
        str(REPO / 'src-tauri/native/RecordingShortcut.swift'),
        str(REPO / 'src-tauri/native/RecordingRecovery.swift'), str(REPO / 'src-tauri/native/RecordingJoin.swift'),
        str(REPO / 'src-tauri/native/ScreenRecordingWriter.swift'),
        str(REPO / 'scripts/verify-recovery.swift'), '-o', str(executable))
    capture_fixture = root / 'capture-input.mp4'
    run('ffmpeg', '-v', 'error', '-nostdin', '-f', 'lavfi', '-i', 'testsrc2=s=320x180:r=30',
        '-f', 'lavfi', '-i', 'sine=frequency=500:sample_rate=44100',
        '-f', 'lavfi', '-i', 'sine=frequency=900:sample_rate=48000',
        '-t', '36', '-map', '0:v', '-map', '1:a', '-map', '2:a',
        '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', str(capture_fixture))
    for mode in ['fragmented', 'fragmented-late-audio']:
        killed_seed(executable, mode, root, capture_fixture, second)
    for mode in ['seed', 'saving', 'publish']:
        killed_seed(executable, mode, root, first, second)
    print(run(str(executable), 'verify', str(root), str(first), str(second)).decode().strip())
    results = [media(root / name, duration) for name, duration in
               [('seed.mp4', 2), ('saving.mp4', 2), ('publish.mp4', 2), ('retried.mp4', 1),
                ('missing/retried-write.mp4', 1), ('partial.mp4', 1), ('delayed.mp4', 1)]]
    results.append(check_colors_and_audio(root / 'seed.mp4'))
    for mode, silent_time, audible_time, system_rate in [
        ('fragmented', 14, 29, 44100),
        ('fragmented-late-audio', 3, 18, 48000),
    ]:
        partial = root / f'recovered-{mode}.mp4'
        info = json.loads(run('ffprobe', '-v', 'error', '-show_streams', '-show_format', '-of', 'json', str(partial)))
        duration = float(info['format']['duration'])
        assert 30 < duration < 36, (mode, duration)
        tracks = [stream for stream in info['streams'] if stream['codec_type'] == 'audio']
        assert [int(track['sample_rate']) for track in tracks] == [system_rate, 48000], info
        run('ffmpeg', '-v', 'error', '-xerror', '-nostdin', '-i', str(partial), '-map', '0', '-f', 'null', '-')
        assert audio_rms(partial, 0, silent_time, system_rate) < 0.001, mode
        assert audio_rms(partial, 1, silent_time, 48000) > 0.05, mode
        assert audio_rms(partial, 0, audible_time, system_rate) > 0.05, mode
        results.append({'file': partial.name, 'duration': duration, 'audio_tracks': 2, 'decoded': True,
                        'audio_dropout_recovered': True})
    (root / 'results.json').write_text(json.dumps(results, indent=2))
    print(json.dumps(results, indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--work-dir', type=Path)
    args = parser.parse_args()
    if args.work_dir:
        args.work_dir.mkdir(parents=True, exist_ok=False)
        verify(args.work_dir.resolve())
    else:
        with tempfile.TemporaryDirectory(prefix='kap2-recovery-') as directory:
            verify(Path(directory))
