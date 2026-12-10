"""Run the same evolution contract as a protection-domain Agel process."""
import json
from pathlib import Path
import socket
import sys
import tempfile
import time

import graphical_console as console


def until_text(machine, needle, seconds):
    """Serial output up to and including `needle`: the desktop returns its
    prompt ("PROCESS RUNNING") while a long process runs, and reports the
    process's end on a later pass."""
    buffer = bytearray()
    deadline = time.monotonic() + seconds
    while needle not in buffer:
        if time.monotonic() > deadline:
            raise TimeoutError(f"no {needle!r} within {seconds} s: {bytes(buffer)!r}")
        try:
            byte = machine.serial.recv(1)
        except socket.timeout:
            continue
        if not byte:
            raise RuntimeError("Agel stopped")
        buffer.extend(byte)
    return buffer.decode("utf-8", errors="replace")


with tempfile.TemporaryDirectory(prefix="agel-evolution-", dir="/tmp") as directory:
    disk = console.prepared_image(sys.argv[1], directory, blank_sectors=1024)
    machine = console.Machine(disk, directory)
    try:
        assert "formatted" in machine.submit(":fs-format")
        fixture = Path("crates/agel-stdlib/tests/evolution.agel").read_text()
        source = "(begin\n" + fixture + "\n)"
        for offset in range(0, len(source), 80):
            word = "file-write" if offset == 0 else "file-append"
            command = f'({word} "evolve.agel" {json.dumps(source[offset:offset + 80])})'
            reply = machine.submit(command)
            assert "error" not in reply.lower(), (command, reply)
        reply = machine.submit(":exec agel -- evolve.agel", 600)
        if "PROCESS RUNNING" in reply:
            reply += until_text(machine, b"exited with status", 600)
            reply += until_text(machine, b"\n", 15)
        assert "=> #t" in reply, reply
        assert "process agel exited with status 0" in reply, reply
        print("Evolution: hosted and native protection-domain contracts passed")
    finally:
        machine.close()
