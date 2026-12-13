"""Verify one full decode and the marker at three known times."""
import json
import subprocess
import sys

path = sys.argv[1]
probe = json.loads(subprocess.check_output(
    ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
     "stream=width,height,avg_frame_rate,nb_frames,codec_name:format=duration",
     "-of", "json", path]
))
video, = probe["streams"]
if (video["width"], video["height"], video["avg_frame_rate"], video["codec_name"],
        int(video["nb_frames"])) != (1280, 720, "30/1", "h264", 1800):
    raise SystemExit(f"Unexpected video stream: {video}")
if abs(float(probe["format"]["duration"]) - 60) >= 1 / 30:
    raise SystemExit("Duration mismatch")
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
     "frames": 1800, "marker_samples": list(sample_ids), "decode_errors": 0}
))
