"""Preserve checkout times only for Swift build inputs with identical bytes."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


def inputs():
    files = subprocess.check_output([
        "git", "ls-files", "-z", "*.swift", "*.h", "*.c", "*.cpp", "*.modulemap", "Package.resolved",
    ])
    for name in files.decode().split("\0"):
        path = Path(name)
        if path.is_file() and not path.is_symlink():
            yield name, path


manifest = Path(sys.argv[1])
if sys.argv[2] == "save":
    state = {name: [hashlib.sha256(path.read_bytes()).hexdigest(), path.stat().st_mtime_ns]
             for name, path in inputs()}
    manifest.write_text(json.dumps(state))
else:
    state = json.loads(manifest.read_text())
    restored = 0
    for name, path in inputs():
        if name in state and hashlib.sha256(path.read_bytes()).hexdigest() == state[name][0]:
            os.utime(path, ns=(path.stat().st_atime_ns, state[name][1]))
            restored += 1
    print(f"Restored timestamps on {restored} unchanged inputs")
