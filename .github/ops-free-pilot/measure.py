"""Measure elapsed time and sampled aggregate RSS for a command tree."""
import json
import platform
import resource
import subprocess
import sys
import time


def resident_kib(root):
    rows = []
    for line in subprocess.check_output(
        ["ps", "-axo", "pid=,ppid=,rss="], text=True
    ).splitlines():
        pid, parent, rss = (int(part) for part in line.split())
        rows.append((pid, parent, rss))
    descendants = {root}
    while True:
        subtree = descendants | {pid for pid, parent, _ in rows if parent in descendants}
        if subtree == descendants:
            return sum(rss for pid, _, rss in rows if pid in descendants)
        descendants = subtree


label, *command = sys.argv[1:]
started = time.monotonic()
with subprocess.Popen(command, start_new_session=True) as process:
    peak = 0
    while process.poll() is None:
        peak = max(peak, resident_kib(process.pid))
        time.sleep(0.05)
    elapsed = time.monotonic() - started
    child_rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    peak = max(peak, child_rss / 1024 if platform.system() == "Darwin" else child_rss)
    print("PILOT_MEASUREMENT " + json.dumps(
        {"job": label, "elapsed_s": round(elapsed, 2),
         "peak_rss_mib": round(peak / 1024, 1), "exit": process.returncode,
         "system": platform.system(), "arch": platform.machine()}
    ), flush=True)
    raise SystemExit(process.returncode)
