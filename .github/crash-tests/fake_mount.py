"""A pretend Sky-Watcher mount (EQ6-R size gears) for crash tests.

It runs in its own process, so it keeps moving when the driver dies, as a real motor board does.
It keeps two things apart:
  register  what the motor board counts, which the driver reads and may overwrite
  true      where the telescope really is, in degrees from home, which nothing but motion changes
A power cut stops the motors and puts the register back to zero. The true position stays.

python fake_mount.py [--serial COM21]     UDP 11880 is the mount, TCP 11881 is the test's control port
Control lines: state | off | on | carry X Y (put the scope at a true position by hand)
"""
import argparse
import json
import socket
import socketserver
import threading
import time

STEPS = 9216000          # per turn of an axis
WORM = 51200             # per turn of the worm
FREQ = 16000000          # timer ticks per second
RATIO = 16               # high speed motion counts this many steps per tick
GOTO = 3.4 * STEPS / 360 # steps per second
ZERO = 0x800000

lock = threading.RLock()


class Axis:
    def __init__(self):
        self.true = 0.0
        self.board_reset()

    def board_reset(self):
        self.reg = 0.0
        self.init = self.running = False
        self.func, self.back, self.period, self.target, self.increment = 1, False, 0, None, 0

    def rate(self):
        if not self.running:
            return 0.0
        if self.func in (0, 2):
            return GOTO * (1 if self.target > self.reg else -1)
        rate = FREQ / max(self.period, 1) * (RATIO if self.func == 3 else 1)
        return -rate if self.back else rate

    def step(self, dt):
        move = self.rate() * dt
        if self.running and self.func in (0, 2) and abs(self.target - self.reg) <= abs(move):
            move, self.running = self.target - self.reg, False
        self.reg += move
        self.true += move * 360 / STEPS


axes = [Axis(), Axis()]
power = True


def hex24(n):
    n = int(round(n)) & 0xFFFFFF
    return f'{n & 255:02X}{n >> 8 & 255:02X}{n >> 16:02X}'


def num(s):
    return int(s[4:6] + s[2:4] + s[0:2], 16)


def reply(line):
    """Answers one command such as :j1, without the carriage return."""
    if len(line) < 3 or line[0] != ':' or line[2] not in '123':
        return '!0'
    cmd, data = line[1], line[3:]
    picked = axes if line[2] == '3' else [axes[int(line[2]) - 1]]
    a = picked[0]
    if cmd == 'e':
        return '=031023'            # firmware 3.16: the basic command set, which EQMOD also uses
    if cmd == 'a':
        return '=' + hex24(STEPS)
    if cmd == 'b':
        return '=' + hex24(FREQ)
    if cmd == 's':
        return '=' + hex24(WORM)
    if cmd == 'g':
        return f'={RATIO:02X}'
    if cmd == 'D':
        return '=' + hex24(FREQ / (STEPS / 86164.0905))
    if cmd in 'jd':
        return '=' + hex24(ZERO + a.reg)
    if cmd == 'h':
        return '=' + hex24(ZERO + (a.target or 0))
    if cmd == 'i':
        return '=' + hex24(a.period)
    if cmd in 'cm':
        return '=' + hex24(3500)
    if cmd == 'q':
        return '=000000' if data.startswith('01') else '!0'
    if cmd == 'f':
        goto = a.func in (0, 2)
        return '={:X}{:X}{:X}'.format((not goto) | a.back << 1 | (a.func in (0, 3)) << 2, int(a.running), int(a.init))
    for a in picked:
        if cmd == 'F':
            a.init = True
        elif cmd in 'KL':
            a.running = False
        elif cmd == 'J':
            if not a.init:
                return '!4'
            if a.func in (0, 2) and a.target is None:
                a.target = a.reg + (-a.increment if a.back else a.increment)
            a.running = True
        elif cmd == 'G':
            if a.running:
                return '!2'
            a.func, a.back, a.target = int(data[0]), int(data[1]) % 2 == 1, None
        elif cmd == 'H':
            a.increment, a.target = num(data), None
        elif cmd == 'S':
            a.target = num(data) - ZERO
        elif cmd == 'I':
            a.period = num(data)
        elif cmd == 'E':
            if a.running:
                return '!2'
            a.reg = float(num(data) - ZERO)
        elif cmd not in 'MUPOVWN':
            return '!0'
    return '='


def state():
    return {
        'power': power,
        'true': [round(a.true, 4) for a in axes],
        'register': [round(a.reg * 360 / STEPS, 4) for a in axes],
        'arcsecPerSecond': [round(a.rate() * 1296000 / STEPS, 3) for a in axes],
        'initialised': [a.init for a in axes],
    }


def control(line):
    global power
    word, *rest = line.split()
    with lock:
        if word == 'off':
            power = False
            for a in axes:
                a.board_reset()
        elif word == 'on':
            power = True
        elif word == 'carry':
            for a, v in zip(axes, rest):
                a.true = float(v)
        return json.dumps(state())


class Control(socketserver.StreamRequestHandler):
    def handle(self):
        for line in self.rfile:
            self.wfile.write((control(line.decode()) + '\n').encode())


def motion():
    last = time.perf_counter()
    while True:
        time.sleep(0.01)
        now = time.perf_counter()
        with lock:
            for a in axes:
                a.step(now - last)
        last = now


def serve_udp():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(('127.0.0.1', 11880))
    while True:
        try:
            data, who = s.recvfrom(256)
        except ConnectionResetError:    # Windows reports a client that went away
            continue
        with lock:
            answers = [reply(c) for c in data.decode('ascii', 'replace').split('\r') if c] if power else []
        for r in answers:
            s.sendto((r + '\r').encode(), who)


def serve_serial(name):
    import serial
    port = serial.Serial(name, 9600, timeout=0.2)
    buffer = b''
    while True:
        buffer += port.read(max(1, port.in_waiting))
        while b'\r' in buffer:
            line, buffer = buffer.split(b'\r', 1)
            with lock:
                r = reply(line.decode('ascii', 'replace').strip()) if power else None
            if r:
                port.write((r + '\r').encode())


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('--serial')
    o = p.parse_args()
    threading.Thread(target=motion, daemon=True).start()
    threading.Thread(target=serve_udp, daemon=True).start()
    if o.serial:
        threading.Thread(target=serve_serial, args=(o.serial,), daemon=True).start()
    socketserver.ThreadingTCPServer.daemon_threads = True
    socketserver.ThreadingTCPServer(('127.0.0.1', 11881), Control).serve_forever()
