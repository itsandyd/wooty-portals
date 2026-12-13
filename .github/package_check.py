"""Check every public Lua file compiles and the TOC builds a complete zip (no game needed)."""
from pathlib import Path, PurePosixPath
import json
import subprocess
import sys
import zipfile

base = Path.cwd()
manifest = base / "WootyPortals.toc"
tracked = set(subprocess.check_output(["git", "ls-files", "-z"], text=True).split("\0"))
lua = sorted(name for name in tracked if name.endswith(".lua") and not name.startswith("starter/"))
if not lua:
    raise SystemExit("No Lua sources")
for name in lua:
    subprocess.run(["luajit", "-b", name, "/dev/null"], check=True)
entries = {manifest.name}
for line in manifest.read_text().splitlines():
    rel = line.strip().replace("\\", "/")
    if line.startswith("## IconTexture:"):
        rel = line.partition(":")[2].strip().replace("\\", "/").removeprefix("Interface/AddOns/WootyPortals/")
    elif not rel or rel.startswith("#"):
        continue
    if PurePosixPath(rel).is_absolute() or ".." in PurePosixPath(rel).parts or rel not in tracked:
        raise SystemExit(f"TOC path absent from the public repository: {rel}")
    entries.add(rel)
with zipfile.ZipFile(sys.argv[1], "x", zipfile.ZIP_DEFLATED) as output:
    for path in sorted(entries):
        output.write(base / path, f"WootyPortals/{path}")
with zipfile.ZipFile(sys.argv[1]) as output:
    if output.testzip() is not None or len(output.namelist()) != len(entries):
        raise SystemExit("Package verification failed")
print("PACKAGE_CHECK " + json.dumps({"qa": "pass", "lua": len(lua), "zip_entries": len(entries)}))
