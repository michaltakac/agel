#!/usr/bin/env python3
"""png.py FILE WIDTH HEIGHT R G B: a plain PNG, without an image library."""
import struct, sys, zlib

f, (w, h, *rgb) = sys.argv[1], map(int, sys.argv[2:])
chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
rows = (b"\0" + bytes(rgb) * w) * h
open(f, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
