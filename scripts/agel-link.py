#!/usr/bin/env python3
"""The computer's end of Agel OS's serial link (boot/os/src/bin/link.rs).

Agel OS on a machine without a network driver asks for sockets over a serial
line; this opens them here, on the computer at the other end.

  scripts/agel-link.py /dev/cu.usbserial-10 [--speed 115200]   a cable
  scripts/agel-link.py --connect HOST:PORT                     an emulator's
                                                               serial socket
  --map 4747=4760    a port Agel OS listens on is 4760 here

Whoever holds this program's ports can talk to Agel OS, so they are opened on
127.0.0.1 only.
"""
import argparse
import os
import selectors
import socket
import struct
import sys
import time

WINDOW, FRAME, OURS, SOCKETS = 16 * 1024, 1024, 24, 48


def crc(data):
    value = 0xFFFF
    for byte in data:
        value ^= byte << 8
        for _ in range(8):
            value = ((value << 1) ^ 0x1021 if value & 0x8000 else value << 1) & 0xFFFF
    return value


def frame(kind, number, data=b""):
    body = kind + bytes([number]) + struct.pack("<H", len(data)) + data
    return b"~" + body + struct.pack("<H", crc(body))


class Line:
    """The serial line: a device or a socket."""

    def __init__(self, arguments):
        if arguments.connect:
            host, port = arguments.connect.rsplit(":", 1)
            for _ in range(600):
                try:
                    self.socket = socket.create_connection((host, int(port)))
                    break
                except OSError:
                    time.sleep(0.1)
            else:
                sys.exit("agel-link: nothing answers at " + arguments.connect)
            self.number = self.socket.fileno()
        else:
            import termios
            import tty

            self.number = os.open(arguments.device, os.O_RDWR | os.O_NOCTTY)
            tty.setraw(self.number)
            settings = termios.tcgetattr(self.number)
            speed = getattr(termios, "B%d" % arguments.speed)
            settings[4] = settings[5] = speed
            settings[2] |= termios.CLOCAL | termios.CREAD
            termios.tcsetattr(self.number, termios.TCSANOW, settings)
        os.set_blocking(self.number, False)


class Relay:
    def __init__(self, line, ports, quiet):
        self.line, self.ports, self.quiet = line, ports, quiet
        self.out, self.input = bytearray(), bytearray()
        self.poll = selectors.DefaultSelector()
        self.poll.register(line.number, selectors.EVENT_READ, ("line", None))
        self.listeners, self.connections = {}, {}
        # Closed here, but not yet by Agel OS: these numbers are not free.
        self.closed = set()

    def say(self, *words):
        if not self.quiet:
            print("agel-link:", *words, file=sys.stderr, flush=True)

    def send(self, kind, number=0, data=b""):
        self.out += frame(kind, number, data)

    def run(self):
        hello = 0
        while True:
            if time.time() - hello > 1:
                hello = time.time()
                self.send(b"H", 0, struct.pack("<Q", int(hello)))
            events = selectors.EVENT_READ | (selectors.EVENT_WRITE if self.out else 0)
            self.poll.modify(self.line.number, events, ("line", None))
            for number, state in list(self.connections.items()):
                self.watch(number, state)
            for key, mask in self.poll.select(0.5):
                kind, number = key.data
                if kind == "line":
                    self.serve_line(mask)
                elif kind == "listener":
                    self.arrived(key.fileobj, number)
                elif number in self.connections:
                    self.serve_connection(number, mask)

    def serve_line(self, mask):
        try:
            if mask & selectors.EVENT_READ:
                data = os.read(self.line.number, 65536)
                if not data:
                    sys.exit("agel-link: the line closed")
                self.input += data
                self.take_frames()
            if mask & selectors.EVENT_WRITE and self.out:
                sent = os.write(self.line.number, self.out[:4096])
                del self.out[:sent]
        except BlockingIOError:
            pass
        except OSError as problem:
            sys.exit("agel-link: %s" % problem)

    def take_frames(self):
        while True:
            start = self.input.find(b"~")
            if start < 0:
                self.input.clear()
                return
            del self.input[:start]
            if len(self.input) < 5:
                return
            length = struct.unpack_from("<H", self.input, 3)[0]
            if length > FRAME:
                del self.input[:1]
                continue
            if len(self.input) < length + 7:
                return
            body = bytes(self.input[1 : length + 5])
            if struct.unpack_from("<H", self.input, length + 5)[0] != crc(body):
                del self.input[:1]
                self.say("a damaged frame; resetting")
                self.reset()
                self.send(b"R")
                continue
            del self.input[: length + 7]
            self.serve(body[:1], body[1], body[4:])

    def reset(self):
        for number in list(self.connections):
            self.drop(number)
        self.closed.clear()

    def finish(self, number):
        """Close a connection and say so; its number is free when both have."""
        if not self.connections[number]["closing"]:
            self.closed.add(number)
        self.drop(number)
        self.send(b"X", number)

    def drop(self, number):
        state = self.connections.pop(number)
        if state["registered"]:
            self.poll.unregister(state["socket"])
        state["socket"].close()

    def watch(self, number, state):
        wanted = 0
        if state["opening"] or state["pending"]:
            wanted |= selectors.EVENT_WRITE
        if state["credit"] > 0 and not state["opening"] and not state["closing"]:
            wanted |= selectors.EVENT_READ
        if wanted == state["registered"]:
            return
        if state["registered"] and wanted:
            self.poll.modify(state["socket"], wanted, ("connection", number))
        elif wanted:
            self.poll.register(state["socket"], wanted, ("connection", number))
        else:
            self.poll.unregister(state["socket"])
        state["registered"] = wanted

    def add(self, number, connection, opening):
        connection.setblocking(False)
        self.connections[number] = {
            "socket": connection, "opening": opening, "pending": bytearray(),
            "credit": WINDOW, "registered": 0, "closing": False,
        }

    def arrived(self, listener, port):
        connection, _ = listener.accept()
        for number in range(OURS, SOCKETS):
            if number not in self.connections and number not in self.closed:
                self.add(number, connection, False)
                self.send(b"N", number, struct.pack("<H", port))
                return
        connection.close()

    def serve_connection(self, number, mask):
        state = self.connections[number]
        try:
            if mask & selectors.EVENT_WRITE:
                if state["opening"]:
                    if state["socket"].getsockopt(socket.SOL_SOCKET, socket.SO_ERROR):
                        raise OSError("refused")
                    state["opening"] = False
                    self.send(b"O", number)
                elif state["pending"]:
                    sent = state["socket"].send(state["pending"][:65536])
                    del state["pending"][:sent]
                    self.send(b"A", number, struct.pack("<H", sent))
                    if state["closing"] and not state["pending"]:
                        self.finish(number)
                        return
            if mask & selectors.EVENT_READ:
                data = state["socket"].recv(min(FRAME, state["credit"]))
                if not data:
                    raise OSError("closed")
                state["credit"] -= len(data)
                self.send(b"D", number, data)
        except BlockingIOError:
            pass
        except OSError:
            self.finish(number)

    def serve(self, kind, number, data):
        state = self.connections.get(number)
        if kind == b"R":
            self.reset()
        elif kind == b"L" and len(data) == 2:
            self.listen(struct.unpack("<H", data)[0])
        elif kind == b"U" and len(data) == 2:
            listener = self.listeners.pop(struct.unpack("<H", data)[0], None)
            if listener:
                self.poll.unregister(listener)
                listener.close()
        elif kind == b"C" and len(data) == 6:
            if state:
                self.drop(number)
            host = socket.inet_ntoa(data[:4])
            connection = socket.socket()
            connection.setblocking(False)
            connection.connect_ex((host, struct.unpack("<H", data[4:])[0]))
            self.add(number, connection, True)
        elif kind == b"Q":
            try:
                found = socket.inet_aton(socket.gethostbyname(data.decode()))
            except (OSError, UnicodeError):
                found = b"\0\0\0\0"
            self.send(b"W", 0, found)
        elif state and kind == b"D":
            state["pending"] += data
        elif state and kind == b"A" and len(data) == 2:
            state["credit"] += struct.unpack("<H", data)[0]
        elif state and kind == b"X":
            state["closing"] = True
            if not state["pending"]:
                self.finish(number)
        elif kind == b"X":
            self.closed.discard(number)

    def listen(self, port):
        if port in self.listeners:
            return
        listener = socket.socket()
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            listener.bind(("127.0.0.1", self.ports.get(port, port)))
        except OSError as problem:
            self.say("port %d: %s" % (self.ports.get(port, port), problem))
            listener.close()
            return
        listener.listen(16)
        listener.setblocking(False)
        self.listeners[port] = listener
        self.poll.register(listener, selectors.EVENT_READ, ("listener", port))
        self.say("Agel OS's port %d is http://127.0.0.1:%d" % (port, self.ports.get(port, port)))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--connect")
    parser.add_argument("--speed", type=int, default=115200)
    parser.add_argument("--map", action="append", default=[])
    parser.add_argument("--quiet", action="store_true")
    arguments = parser.parse_args()
    if bool(arguments.device) == bool(arguments.connect):
        parser.error("give a serial device or --connect")
    ports = dict(tuple(map(int, pair.split("="))) for pair in arguments.map)
    try:
        Relay(Line(arguments), ports, arguments.quiet).run()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
