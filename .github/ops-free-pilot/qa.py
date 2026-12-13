"""Verify one full decode and the marker at three known times."""
import json
import subprocess
import sys

path = sys.argv[1]
probe = json.loads(subprocess.check_output(
    ["ffprobe", "-v", "error", "-show_entries",
     "stream=codec_type,width,height,avg_frame_rate,nb_frames,codec_name,duration,sample_rate:format=duration",
     "-of", "json", path]
))
video, = (stream for stream in probe["streams"] if stream["codec_type"] == "video")
audio, = (stream for stream in probe["streams"] if stream["codec_type"] == "audio")
if (video["width"], video["height"], video["avg_frame_rate"], video["codec_name"],
        int(video["nb_frames"])) != (1280, 720, "30/1", "h264", 1800):
    raise SystemExit(f"Unexpected video stream: {video}")
if abs(float(video["duration"]) - 60) > 0.001:
    raise SystemExit(f"Video duration mismatch: {video['duration']}")
# AAC priming and end padding can extend the container past the last video frame.
max_aac_padding = 3 * 1024 / int(audio["sample_rate"])
audio_duration = float(audio["duration"])
container_duration = float(probe["format"]["duration"])
if (audio["codec_name"] != "aac" or abs(audio_duration - 60) > max_aac_padding
        or abs(container_duration - max(60, audio_duration)) > 0.002):
    raise SystemExit(f"Unexpected audio/container duration: {audio_duration}/{container_duration}")
subprocess.run(["ffmpeg", "-v", "error", "-xerror", "-i", path, "-map", "0:a:0",
                "-f", "null", "-"], check=True)
sample_ids = (0, 900, 1799)
select = "+".join(f"eq(n,{n})" for n in sample_ids)
pixels = subprocess.check_output(
    ["ffmpeg", "-v", "error", "-xerror", "-i", path, "-vf",
     f"select='{select}',format=rgb24", "-fps_mode", "passthrough",
     "-c:v", "rawvideo", "-threads", "1", "-f", "rawvideo", "-"]
)
if len(pixels) != 3 * 1280 * 720 * 3:
    raise SystemExit("Missing verification frames")
for index, frame in enumerate(sample_ids):
    x = 48 + (frame * 1160 // 1799)
    offset = ((index * 720 + 636) * 1280 + x) * 3
    red, green, blue = pixels[offset:offset + 3]
    if not (red >= 220 and 100 <= green <= 165 and blue <= 85):
        raise SystemExit(f"Marker mismatch at frame {frame}: {(red, green, blue)}")
print("PILOT_RENDER_QA " + json.dumps(
    {"qa": "pass", "duration_s": 60, "fps": 30, "width": 1280, "height": 720,
     "frames": 1800, "marker_samples": list(sample_ids), "decode_errors": 0,
     "audio_duration_s": audio_duration, "container_duration_s": container_duration}
))
