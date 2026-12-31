#!/usr/bin/env python3
"""Read 32-bit words from a PCI BAR through sysfs, read-only.

  bar_words.py BDF BAR OFFSET COUNT

Prints the COUNT words at OFFSET of resource<BAR> as comma-separated hex.
Runs as root; the endpoint must decode memory (the runner enables it).
"""

import mmap
import os
import sys


def main(bdf, bar, offset, count):
    bar, offset, count = int(bar), int(offset, 0), int(count)
    page = offset & ~(mmap.PAGESIZE - 1)
    fd = os.open(f"/sys/bus/pci/devices/{bdf}/resource{bar}", os.O_RDONLY | os.O_SYNC)
    m = mmap.mmap(
        fd, offset - page + 4 * count, mmap.MAP_SHARED, mmap.PROT_READ, offset=page
    )
    at = offset - page
    words = [
        int.from_bytes(m[at + 4 * i : at + 4 * i + 4], "little") for i in range(count)
    ]
    print(",".join(f"{w:08x}" for w in words))
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 5:
        print(__doc__, file=sys.stderr)
        sys.exit(64)
    sys.exit(main(*sys.argv[1:]))
