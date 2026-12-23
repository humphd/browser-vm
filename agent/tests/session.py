#!/usr/bin/env python3
"""Plays the web page against a real deskd, inside throwaway namespaces.

Run by tests/run.sh, as root of its own user namespace.
"""
import hashlib, os, select, signal, struct, subprocess, sys, time, tty

HELLO, APPS, EXIT, HALT, OPEN, RESIZE, CLOSE, DATA, ACK = 1, 2, 3, 4, 10, 11, 12, 20, 21
TITLE, STATS, ASK, ASK_STATS = 5, 6, 7, 13


class Page:
    def __init__(self, deskd):
        self.wire, slave = os.openpty()
        tty.setraw(slave)
        self.proc = subprocess.Popen([deskd, os.ttyname(slave)])
        self.buf, self.out = b"", {}
        self.exits, self.accepted, self.machine = {}, {}, []
        self.draws = True
        self.titles = {}

    def send(self, ch, kind, payload=b""):
        msg = struct.pack("<BBH", ch, kind, len(payload)) + payload
        while msg:
            msg = msg[os.write(self.wire, msg[:1024]):]
            self.poll(0)

    def open(self, ch, cols=80, rows=24, app=""):
        self.out[ch] = b""
        self.exits.pop(ch, None)
        self.send(ch, OPEN, struct.pack("<HH", cols, rows) + app.encode())

    def poll(self, wait):
        if not select.select([self.wire], [], [], wait)[0]:
            return
        self.buf += os.read(self.wire, 65536)
        while len(self.buf) >= 4:
            ch, kind, n = struct.unpack("<BBH", self.buf[:4])
            if len(self.buf) < 4 + n:
                return
            p, self.buf = self.buf[4 : 4 + n], self.buf[4 + n :]
            if kind == DATA:
                self.out[ch] = self.out.get(ch, b"") + p
                if self.draws:
                    os.write(self.wire, struct.pack("<BBHI", ch, ACK, 4, len(self.out[ch])))
            elif kind == EXIT:
                self.exits[ch] = p[0]
            elif kind == ACK:
                self.accepted[ch] = struct.unpack("<I", p)[0]
            elif kind == TITLE:
                self.titles.setdefault(ch, []).append(p.decode())
            else:
                self.machine.append((kind, p))

    def until(self, what, cond, limit=8):
        end = time.time() + limit
        while not cond():
            if time.time() > end:
                sys.exit(f"FAIL {what}\n  output: { {c: o[-200:] for c, o in self.out.items()} }\n  exits: {self.exits}")
            self.poll(0.05)
        print("ok  ", what)

    def run(self, ch, line, want):
        start = len(self.out[ch])
        self.send(ch, DATA, line.encode() + b"\r")
        self.until(f"[{ch}] {line!r} prints {want!r}", lambda: want.encode() in self.out[ch][start:])


p = Page(sys.argv[1])
p.until("says hello, then lists the apps", lambda: [k for k, _ in p.machine] == [HELLO, APPS])
assert p.machine[1][1] == b"echoer\tEchoer\tSays one thing\t\nsleeper\tSleeper\t\t\n", p.machine

for ch in (1, 2, 3, 4):
    p.open(ch, 80 + ch, 24)
    p.run(ch, "echo sh$((40+2))", "sh42")
ttys = set()
for ch in (1, 2, 3, 4):
    p.run(ch, f"echo =$(tty)=", "=/dev/pts/")
    ttys.add(p.out[ch].rsplit(b"=/dev/pts/", 1)[1].split(b"=")[0])
    p.run(ch, "stty size", f"24 {80 + ch}")
assert len(ttys) == 4, ttys
print("ok   four different terminals")

p.run(1, "id -un; id -G | tr ' ' .", "sreehari")
p.send(2, RESIZE, struct.pack("<HH", 133, 41))
p.run(2, "stty size", "41 133")

# Windows are named after what's in front, and back to nothing at the prompt
assert not p.titles, p.titles
p.send(2, DATA, b"sleep 1.2\r")
p.until("a running program names its window", lambda: p.titles.get(2) == ["Sleeper"])
p.until("and the prompt clears it", lambda: p.titles[2] == ["Sleeper", ""])
p.send(2, DATA, b"cat | cat\r")
p.until("a program that isn't an app goes by its own name", lambda: p.titles[2][-1] == "cat")
p.send(2, DATA, b"\x04")
p.until("closing it clears that too", lambda: p.titles[2][-1] == "")
p.send(0, ASK_STATS)
p.until("sends its stats", lambda: p.machine[-1][0] == STATS)
s = p.machine[-1][1].decode().split("\t")
assert len(s) == 5 and all(int(n) > 0 for n in s[1:]) and int(s[3]) < int(s[2]), s

# 100 KB typed in one go arrives whole
paste = b"".join(b"%07d\n" % i for i in range(12800))
p.run(3, "stty -echo; cat > /tmp/paste; md5sum < /tmp/paste", "stty")
time.sleep(0.3)
p.send(3, DATA, b"")
for i in range(0, len(paste), 2048):
    p.send(3, DATA, paste[i : i + 2048])
p.send(3, DATA, b"\x04")
p.until("100 KB paste arrives intact", lambda: hashlib.md5(paste).hexdigest().encode() in p.out[3], 20)

# A page that has stopped drawing pauses the program, and Ctrl+C still gets through
p.draws = False
before = len(p.out[4])
p.send(4, DATA, b"yes\r")
time.sleep(0.5)
for _ in range(400):
    p.poll(0.005)
ahead = len(p.out[4]) - before
assert 60_000 < ahead < 75_000, ahead
print(f"ok   `yes` paused after {ahead} bytes")
p.send(4, DATA, b"\x03")
p.draws = True
p.send(4, ACK, struct.pack("<I", len(p.out[4])))
p.run(4, "echo back$((1+1))", "back2")

p.send(1, DATA, b"exit 3\r")
p.until("exit closes only its own window", lambda: p.exits == {1: 3})
p.run(2, "echo still$((1+1))", "still2")
p.open(1, app="echoer")
p.until("an app runs, and its last words arrive before it leaves", lambda: p.exits.get(1) == 5 and b"last words" in p.out[1])
p.open(1, app="rm -rf")
p.until("an unknown app is refused", lambda: p.exits.get(1) == 127)

p.open(1, app="sleeper")
time.sleep(0.4)
alive = lambda: subprocess.run(["pgrep", "-f", "sleep 98765"], capture_output=True).returncode == 0
assert alive()
p.send(1, CLOSE)
p.until("closing a window ends its program", lambda: not alive())

asks = lambda: [m[1] for m in p.machine if m[0] == ASK]
p.run(2, r"printf 'notify\thi\tthere\n\nwallpaper\t' > /run/desktop; echo half$((1+1))", "half2")
p.run(2, r"printf 'dusk\n' > /run/desktop; echo rest$((1+1))", "rest2")
p.until("programs can ask the desktop for things", lambda: asks() == [b"notify\thi\tthere", b"wallpaper\tdusk"])
p.run(2, "yes too-long | tr -d '\\n' | head -c 200000 > /run/desktop; echo > /run/desktop; echo flood$((1+1))", "flood2")
p.run(2, "echo after > /run/desktop; echo ok$((1+1))", "ok2")
p.until("a flood is dropped and the next ask still works", lambda: asks()[2:] == [b"after"])
p.run(2, "echo poweroff > /run/desktop; echo asked$((1+1))", "asked2")
p.until("poweroff reaches the page", lambda: (HALT, b"") in p.machine)

cpu = lambda: sum(map(int, open(f"/proc/{p.proc.pid}/stat").read().rsplit(")", 1)[1].split()[11:13]))
a = cpu(); time.sleep(1.5); b = cpu()
assert b - a <= 2, f"busy while idle: {b - a} ticks"
print("ok   idle when nothing happens")
assert p.proc.poll() is None
p.proc.send_signal(signal.SIGKILL)
