#!/usr/bin/env python3
"""Controller check inside a running Olo session. Run with sudo.

Olo has no gamepad handling of its own: the Thor's controller reaches it as a
mouse through InputPlumber, when thor-pad-mouse has switched the controller's
profile for a desktop (with olo-on-armada's drop-in, Olo counts as one). This
writes right-stick and R1 events into the built-in controller, which
InputPlumber has grabbed, and checks that Olo's pointer moves the right way
and that R1 clicks. Hands off the controls while it runs.
"""
import glob
import json
import os
import socket
import struct
import fcntl
import sys
import time

EV_SYN, EV_KEY, EV_ABS = 0, 1, 3
ABS_RX, ABS_RY = 3, 4
BTN_TR = 0x137
EVENT = struct.Struct('llHHi')
ABSINFO = struct.Struct('6i')
UID = int(os.environ.get('SUDO_UID', os.getuid()))


def ipc(request):
    socks = [p for p in glob.glob(f'/run/user/{UID}/olo-wayland-*.sock') if os.path.basename(p).count('-') == 2]
    if not socks:
        sys.exit('No Olo session is running.')
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(20)
        s.connect(sorted(socks)[-1])
        s.sendall((json.dumps(request) + '\n').encode())
        return json.loads(s.makefile().readline())


def bit(event, kind, code):
    words = open(f'/sys/class/input/{event}/device/capabilities/{kind}').read().split()
    value = 0
    for word in words:
        value = value << (struct.calcsize('l') * 8) | int(word, 16)
    return bool(value >> code & 1)


def find_pad():
    for path in sorted(glob.glob('/dev/inputplumber/by-hidden/event*')):
        event = os.path.basename(path)
        if bit(event, 'abs', ABS_RX) and bit(event, 'key', BTN_TR):
            return f'/dev/input/{event}'
    sys.exit('No InputPlumber-managed controller with a right stick found.')


def where():
    """The pointer, in global logical coordinates, and its display."""
    display = ipc({'type': 'pointer_display'})['name']
    frames = ipc({'type': 'pointer_trace', 'output': display}).get('frames') or []
    return display, (frames[-1]['real'] if frames else None)


def main():
    if os.geteuid() != 0:
        sys.exit('Run with sudo: it writes into the controller.')
    pad = os.open(find_pad(), os.O_RDWR)
    raw = bytearray(ABSINFO.size)
    fcntl.ioctl(pad, 0x80184540 + ABS_RX, raw)
    full = ABSINFO.unpack(raw)[2]
    send = lambda kind, code, value: os.write(pad, EVENT.pack(0, 0, kind, code, value) + EVENT.pack(0, 0, EV_SYN, 0, 0))
    # A known place to start: the middle of the main display.
    main_out = next(o for o in ipc({'type': 'outputs'})['outputs'] if o['main'])
    ipc({'type': 'focus_display', 'output': main_out['name']})
    time.sleep(0.3)
    failures = []

    def push(code, value, seconds=0.4):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            send(EV_ABS, code, value)  # the real stick keeps reporting rest; re-assert
            time.sleep(0.004)
        send(EV_ABS, code, 0)
        time.sleep(0.25)

    try:
        for label, code, sign, axis in (('right stick right', ABS_RX, 1, 0), ('right stick left', ABS_RX, -1, 0),
                                        ('right stick down', ABS_RY, 1, 1), ('right stick up', ABS_RY, -1, 1)):
            _, before = where()
            push(code, sign * full)
            _, after = where()
            if before is None or after is None:
                print(f'FAIL  {label}: Olo reported no pointer position')
                failures.append(label)
                continue
            moved = (after[0] - before[0], after[1] - before[1])
            ok = moved[axis] * sign > 20 and abs(moved[1 - axis]) < abs(moved[axis]) / 3
            print(f"{'PASS' if ok else 'FAIL'}  {label}: pointer moved ({moved[0]:.0f}, {moved[1]:.0f})")
            if not ok:
                failures.append(label)
        # R1 is the left button: held on a window's tab while the stick
        # moves, it drags the window.
        wins = [w for w in ipc({'type': 'list_windows'})['windows'] if not w['minimized']]
        if not wins:
            print('SKIP  R1 drag: no window open')
        else:
            w = wins[0]
            tab = w['tab_frame']
            ipc({'type': 'synthetic', 'events': [{'type': 'move', 'x': tab['x'] + tab['width'] / 2, 'y': tab['y'] + tab['height'] / 2}]})
            time.sleep(0.2)
            send(EV_KEY, BTN_TR, 1)
            time.sleep(0.15)
            push(ABS_RX, full // 2, 0.4)
            send(EV_KEY, BTN_TR, 0)
            time.sleep(0.3)
            after = next(x for x in ipc({'type': 'list_windows'})['windows'] if x['id'] == w['id'])
            dx = after['frame']['x'] - w['frame']['x']
            ok = dx > 10
            print(f"{'PASS' if ok else 'FAIL'}  R1 held + right stick drags '{w['title']}': moved {dx} to the right")
            if not ok:
                failures.append('R1 drag')
    finally:
        for code in (ABS_RX, ABS_RY):
            send(EV_ABS, code, 0)
        send(EV_KEY, BTN_TR, 0)
    print('gamepad:', 'all passed' if not failures else 'FAILED')
    sys.exit(1 if failures else 0)


if __name__ == '__main__':
    main()
