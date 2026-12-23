#!/usr/bin/env python3
"""entry-of.py JOURNAL TEXT: the id of the first entry whose record holds
TEXT. Ids are counted as the store counts them, one per entry record."""
import re, sys

n = 0
for line in open(sys.argv[1], encoding="utf-8"):
    if re.match(r"\(\d+ entry(-at)? ", line):
        n += 1
        if sys.argv[2] in line:
            print(n)
            break
