#!/usr/bin/env python3
"""Agel OS end to end, on an emulated machine: scripts/test-os.py [virt|raspi4]

UltimateAgel boots on seL4 and is used as a person would, through its web UI,
with a scripted model. It grows a program on request, changes its own source
and restarts on it, survives the power being cut, and comes back from three
kinds of bad change: one that does not read, one that fails while running,
and one that brings its whole protection domain down.
"""
import http.client
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MACHINE = sys.argv[1] if len(sys.argv) > 1 else "virt"
# Emulation on a busy computer is slow; a step that is merely slow passes.
PATIENCE = float(os.environ.get("AGEL_OS_PATIENCE", "1800"))
WORK = tempfile.mkdtemp(prefix="agel-os.")


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


UI, MODEL, LINK = free_port(), free_port(), free_port()
URL = "http://127.0.0.1:%d" % UI
CONSOLE = os.path.join(WORK, "console")
DISK = os.path.join(WORK, "disk.img")


def call(text):
    return "Doing it.\n```call\n%s\n```" % text


def quoted(text):
    return '"%s"' % text.replace("\\", "\\\\").replace('"', '\\"')


TALLY = """(def tally/start 0)
(def tally/view (fn (n now) (list 'column (list 'big n) (list 'button "Another glass" 'add 1))))
(def tally/act (fn (n event value now) (+ n value)))"""

DEPTH = """(defextension "depth" "Recurses to the evaluator's limit." #t)
(def deep-sum (fn (n) (if (= n 0) 0 (+ 1 (deep-sum (- n 1))))))
(on 'boot (fn (url) (io/print (str (list "deep: " (deep-sum 2800) "\\n")))))
(on 'boot (fn (url) (with-handler (* p) (io/print "deeper: signalled\\n") (deep-sum 1000000))))
"""

# Allocates until the domain has no memory left, a few seconds after boot.
DOOM = """(defextension "doom" "Brings the world down." #t)
(def doom-grow (fn (text) (doom-grow (cat text text))))
(def doom-at (+ (clock/ms) 4000))
(on 'tick (fn (now) (if (< doom-at (clock/ms)) (doom-grow "0123456789abcdef") nil)))
"""

REPLIES = [
    # 1. a program on request, checked and live
    call("(program \"make\" \"tally\" \"Glasses of water\" %s %s)" % (quoted(TALLY), quoted("(= (tally/act 2 'add 1 0) 3)"))),
    "Your counter is on the Programs page.",
    # 2. a change to the system's own source, and a file it loads at boot
    call('(edit "/ultimate/web.agel" "hover:bg-accent\\\\\\">ULTIMATE</a>" "hover:bg-accent\\\\\\">AGEL OS</a>")\n'
         '(write "/home/.ultimate/extensions/depth.agel" %s)' % quoted(DEPTH)),
    call("(restart)"),
    "The name is changed.",
    # 3. a change that does not read
    call('(edit "/ultimate/web.agel" "hover:bg-accent\\\\\\">AGEL OS</a>" "hover:bg-accent\\\\\\">BROKEN</a>\\"))) (")'),
    call("(restart)"),
    "That change was refused.",
    # 4. a change that passes the self-test and then exhausts the domain
    call('(write "/ultimate/extensions/doom.agel" %s)\n'
         '(edit "/ultimate/manifest" "extensions/programs.agel" "extensions/programs.agel\\nextensions/doom.agel")' % quoted(DOOM)),
    call("(restart)"),
    # It may answer before the change does its damage; then the news wakes it.
    ["stopped the system", "That change took the system down and was rolled back."],
    "I restarted with it.",
]


def fail(message):
    print("agel os: FAIL: " + message)
    print(open(CONSOLE, errors="replace").read()[-4000:])
    sys.exit(1)


class Machine:
    """One power-on of the emulated machine, and the processes beside it."""

    def __init__(self, built):
        self.parts = []
        image = os.path.join(built, "agel-os.img")
        open(CONSOLE, "ab").close()
        self.before = os.path.getsize(CONSOLE)
        if MACHINE == "virt":
            line = ["-machine", "virt,virtualization=on", "-cpu", "cortex-a53", "-m", "2G",
                    "-global", "virtio-mmio.force-legacy=false",
                    "-chardev", "file,id=console,append=on,path=" + CONSOLE, "-serial", "chardev:console",
                    "-device", "loader,file=%s,addr=0x70000000,cpu-num=0" % image,
                    "-drive", "if=none,format=raw,id=disk,cache=unsafe,file=" + DISK,
                    "-device", "virtio-blk-device,drive=disk,bus=virtio-mmio-bus.0",
                    "-netdev", "user,id=net,hostfwd=tcp:127.0.0.1:%d-:4747" % UI,
                    "-device", "virtio-net-device,netdev=net,bus=virtio-mmio-bus.8"]
        else:
            line = ["-machine", "raspi4b",
                    "-serial", "tcp:127.0.0.1:%d,server=on,wait=off" % LINK,
                    "-chardev", "file,id=console,append=on,path=" + CONSOLE, "-serial", "chardev:console",
                    "-global", "arm_gic.has-security-extensions=on",
                    "-device", "loader,force-raw=on,addr=0,file=" + os.path.join(built, "firmware.bin"),
                    "-device", "loader,force-raw=on,file=%s,addr=0x10000000" % image,
                    "-drive", "if=sd,format=raw,cache=unsafe,file=" + DISK]
        self.start(["qemu-system-aarch64", "-display", "none", "-monitor", "none", "-no-reboot"] + line)
        if MACHINE != "virt":
            self.start([sys.executable, os.path.join(ROOT, "scripts/agel-link.py"),
                        "--connect", "127.0.0.1:%d" % LINK, "--map", "4747=%d" % UI,
                        "--map", "%d=%d" % (MODEL, MODEL)])

    def start(self, line):
        errors = open(os.path.join(WORK, "errors"), "a")
        self.parts.append(subprocess.Popen(line, stdin=subprocess.DEVNULL, stdout=errors, stderr=errors))

    def console(self):
        with open(CONSOLE, "rb") as log:
            log.seek(self.before)
            return log.read().decode(errors="replace").replace("\r", "")

    def wait(self, what, text=None, count=1):
        """Until the console has said `text` that often, or the page has `what`."""
        until = time.time() + PATIENCE
        while time.time() < until:
            if self.parts[0].poll() is not None:
                fail("the emulator stopped: " + open(os.path.join(WORK, "errors")).read()[-1000:])
            if text is not None:
                if self.console().count(text) >= count:
                    return
            elif what():
                return
            time.sleep(0.5)
        fail("timed out waiting for " + (text or what.__name__))

    def cut_power(self):
        for part in reversed(self.parts):
            part.kill()
            part.wait()


def get(path):
    try:
        with urllib.request.urlopen(URL + path, timeout=PATIENCE) as answer:
            return answer.read().decode()
    except (OSError, http.client.HTTPException):
        return ""


def post(path, body):
    request = urllib.request.Request(URL + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
    for _ in range(20):
        try:
            with urllib.request.urlopen(request, timeout=PATIENCE) as answer:
                return answer.read().decode()
        except (OSError, http.client.HTTPException):
            time.sleep(1)
    fail("POST %s was not answered" % path)


def ask(machine, text, answer, minimum=1):
    """Say something to @ultimate and wait for what it finally says."""
    post("/api/submit", {"text": text, "mode": "steer"})

    def answered():
        return get("/?conversation=2").count(answer) >= minimum
    answered.__name__ = repr(answer)
    machine.wait(answered)


def step(text):
    print("agel os (%s): %s [ok]" % (MACHINE, text), flush=True)


def main():
    built = os.path.join(ROOT, "target/os", MACHINE)
    if "--no-build" not in sys.argv:
        subprocess.run([os.path.join(ROOT, "scripts/build-os.sh"), MACHINE], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    home = os.path.join(WORK, "home")
    shutil.copytree(os.path.join(ROOT, "boot/os/home"), home)
    settings = os.path.join(home, ".ultimate/settings.json")
    changed = json.load(open(settings))
    changed["openai"]["baseUrl"] = "http://gateway:%d/v1" % MODEL
    json.dump(changed, open(settings, "w"))
    subprocess.run([os.path.join(ROOT, "target/release/agel-os-disk"), "make", DISK, "256"]
                   + (["--partition"] if MACHINE == "raspi4" else [])
                   + [os.path.join(built, "files") + "=/os", home + "=/home", os.path.join(ROOT, "ultimate") + "=/ultimate"],
                   check=True, stdout=subprocess.DEVNULL)
    script = os.path.join(WORK, "replies.json")
    json.dump(REPLIES, open(script, "w"))
    model = subprocess.Popen([sys.executable, os.path.join(ROOT, "scripts/agel-model.py"), "--port", str(MODEL),
                              "--script", script, "--log", os.path.join(WORK, "model.log")], stderr=subprocess.DEVNULL)
    machine = Machine(built)
    try:
        started = time.time()
        machine.wait(None, "Ultimate: http://")
        machine.wait(lambda: 'data-ui="wordmark"' in get("/"))
        step("UltimateAgel serves its UI from an seL4 protection domain, %d s after power-on" % (time.time() - started))

        # Connections that come and go, half of them hung up on half way, must
        # leave the network as it was: each page still arrives whole.
        for turn in range(60):
            with socket.create_connection(("127.0.0.1", UI), timeout=PATIENCE) as visitor:
                visitor.sendall(b"GET /%s HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n" % (b"" if turn % 2 else b"favicon.svg"))
                visitor.recv(100)
        if "</html>" not in get("/"):
            fail("a page did not arrive whole after many short connections")
        step("sixty connections, half cut off mid-page, and the next page is whole")

        ask(machine, "Make me a counter for glasses of water.", "Your counter is on the Programs page.")
        page = get("/?surface=programs")
        if 'data-program="tally"' not in page or "Another glass" not in page:
            fail("the program is not on the page")
        for _ in range(3):
            post("/api/program-act", {"program": "tally", "event": "add", "value": "1"})
        if ">3</div>" not in get("/?surface=programs"):
            fail("three presses did not make 3")
        step("a program grown from one sentence, checked, live and pressed")

        ask(machine, "Call yourself Agel OS.", "The name is changed.")
        machine.wait(None, "os: swapped to the changed core")
        if ">AGEL OS</a>" not in get("/"):
            fail("the changed core does not serve the change")
        machine.wait(None, "deep: 2800")
        machine.wait(None, "deeper: signalled")
        machine.wait(None, "the new core has proved itself")
        step("it changed its own source, passed its self-test, restarted on it, and proved itself")

        machine.cut_power()
        machine = Machine(built)
        machine.wait(None, "Ultimate: http://")
        machine.wait(lambda: ">AGEL OS</a>" in get("/"))
        if ">3</div>" not in get("/?surface=programs"):
            fail("the program's state did not survive the power cut")
        step("power cut: the changed core, the program and its state came back")

        ask(machine, "Now break yourself.", "That change was refused.")
        if ">AGEL OS</a>" not in get("/"):
            fail("the core was not rolled back after a change that does not read")
        if "the changed core failed" not in machine.console():
            fail("the console did not say why the change was refused")
        step("a change that does not read never ran: rolled back, and the agent told why")

        ask(machine, "Now eat all the memory.", "That change took the system down and was rolled back.")
        console = machine.console()
        if "keeper: the world panicked" not in console or "os: went back to an earlier core" not in console:
            fail("the keeper did not restart the world")
        if ">AGEL OS</a>" not in get("/") or ">3</div>" not in get("/?surface=programs"):
            fail("the system did not come back as it was")
        told = open(os.path.join(WORK, "model.log")).read()
        if "Build rolled back: the new core stopped the system" not in told:
            fail("the agent was not told its change stopped the system")
        step("a change that took the whole domain down: the keeper restarted it on the last good core")

        machine.cut_power()
        files = subprocess.run([os.path.join(ROOT, "target/release/agel-os-disk"), "list", DISK],
                               capture_output=True, text=True, check=True).stdout
        if "/home/ultimate/journal.agel" not in files or "doom.agel" in files:
            fail("the disk does not hold what it should:\n" + files[-2000:])
        step("the disk reads the same from outside")
    finally:
        machine.cut_power()
        model.kill()
        if os.environ.get("KEEP"):
            print("kept " + WORK)
        else:
            shutil.rmtree(WORK, ignore_errors=True)


if __name__ == "__main__":
    main()
