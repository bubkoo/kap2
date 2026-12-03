"""Validate the MP4 published by the native export regression."""
import json
import subprocess
import sys

output = sys.argv[1]
probe = subprocess.run(
    ["ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", output],
    check=True, capture_output=True, text=True,
)
metadata = json.loads(probe.stdout)
video, = [stream for stream in metadata["streams"] if stream["codec_type"] == "video"]
audio, = [stream for stream in metadata["streams"] if stream["codec_type"] == "audio"]
assert video["codec_name"] == "h264", video
assert (video["width"], video["height"]) == (480, 270), video
assert abs(float(metadata["format"]["duration"]) - 3) < 0.1, metadata["format"]
assert abs(float(audio["duration"]) - 3) < 0.1, audio
subprocess.run(["ffmpeg", "-v", "error", "-xerror", "-nostdin", "-i", output,
                "-map", "0:v:0", "-map", "0:a:0", "-f", "null", "-"], check=True)
print("PASS cropped MP4 has the expected duration, dimensions and decodable video and audio")
