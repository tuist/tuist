"""Prints how many 2 MiB chunks of a memory image hold a non-zero byte: the
chunks an archive with memory stores (pkg/archive/memory.go)."""
import sys

CHUNK = 2 << 20
ZERO = bytes(CHUNK)
count = 0
with open(sys.argv[1], "rb") as f:
    while True:
        b = f.read(CHUNK)
        if not b:
            break
        if b != ZERO[: len(b)]:
            count += 1
print(count)
