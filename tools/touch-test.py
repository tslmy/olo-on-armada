#!/usr/bin/env python3
"""Touch check on the AYN Thor, inside a running Olo session. Run with sudo.

Writes real multitouch events into each touch panel's own evdev node, so they
go through libinput and Olo exactly as a finger's would. For each screen it
puts a Tracker window there (over Olo's IPC), drags it by its tab with a
finger on that screen's panel, and checks that the window moved by the
amount dragged and stayed on that screen. It then drags on the top screen
again after a window came from the bottom one (the case that broke).

Hands off the screens while it runs. Exits non-zero on a failure.
"""
import fcntl
import glob
import json
import os
import socket
import struct
import sys
import time

EV_SYN, EV_KEY, EV_ABS = 0, 1, 3
SYN_REPORT = 0
BTN_TOUCH = 0x14a
ABS_X, ABS_Y = 0x00, 0x01
ABS_MT_SLOT, ABS_MT_POSITION_X, ABS_MT_POSITION_Y, ABS_MT_TRACKING_ID = 0x2f, 0x35, 0x36, 0x39
EVENT = struct.Struct('llHHi')
ABSINFO = struct.Struct('6i')
UID = int(os.environ.get('SUDO_UID', os.getuid()))
PANELS = {'DSI-2': 'top_touchscreen', 'DSI-1': 'bottom_touchscreen'}


def ipc(request):
    socks = [p for p in glob.glob(f'/run/user/{UID}/olo-wayland-*.sock') if p.rsplit('/', 1)[1].count('-') == 2]
    if not socks:
        sys.exit('No Olo session is running.')
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(20)
        s.connect(sorted(socks)[-1])
        s.sendall((json.dumps(request) + '\n').encode())
        return json.loads(s.makefile().readline())


def absinfo(fd, code):
    buf = bytearray(ABSINFO.size)
    fcntl.ioctl(fd, 0x80184540 + code, buf)  # EVIOCGABS(code)
    _, lo, hi, *_ = ABSINFO.unpack(buf)
    return lo, hi


class Panel:
    def __init__(self, name):
        for path in glob.glob('/sys/class/input/event*'):
            if open(f'{path}/device/name').read().strip() == name:
                self.node = '/dev/input/' + os.path.basename(path)
                break
        else:
            sys.exit(f'No touch panel named {name}.')
        self.fd = os.open(self.node, os.O_RDWR)
        self.x = absinfo(self.fd, ABS_MT_POSITION_X)
        self.y = absinfo(self.fd, ABS_MT_POSITION_Y)
        self.tracking = 4000

    def emit(self, *events):
        now = time.time()
        data = b''.join(EVENT.pack(int(now), int(now % 1 * 1e6), t, c, v) for t, c, v in events)
        os.write(self.fd, data + EVENT.pack(int(now), 0, EV_SYN, SYN_REPORT, 0))

    def at(self, rx, ry):
        return [(EV_ABS, ABS_MT_POSITION_X, rx), (EV_ABS, ABS_MT_POSITION_Y, ry), (EV_ABS, ABS_X, rx), (EV_ABS, ABS_Y, ry)]

    def drag(self, path, step_s=0.012):
        self.tracking += 1
        (rx, ry), rest = path[0], path[1:]
        self.emit((EV_ABS, ABS_MT_SLOT, 0), (EV_ABS, ABS_MT_TRACKING_ID, self.tracking), (EV_KEY, BTN_TOUCH, 1), *self.at(rx, ry))
        time.sleep(0.15)  # a press, not a flick
        for rx, ry in rest:
            self.emit(*self.at(rx, ry))
            time.sleep(step_s)
        time.sleep(0.1)
        self.emit((EV_ABS, ABS_MT_SLOT, 0), (EV_ABS, ABS_MT_TRACKING_ID, -1), (EV_KEY, BTN_TOUCH, 0))
        time.sleep(0.3)


def outputs():
    return {o['name']: o for o in ipc({'type': 'outputs'})['outputs']}


def geometry(o):
    """The output's place and logical size (landscape when turned)."""
    w, h = o['current_mode']['width'], o['current_mode']['height']
    if o['rotation'] in (90, 270):
        w, h = h, w
    return o['position'][0], o['position'][1], w / o['scale'], h / o['scale']


def raw_for(panel, o, gx, gy):
    """The panel's raw coordinates for global logical point (gx, gy): the
    inverse of smithay's transform_point_in, as app_server maps a touch."""
    ox, oy, lw, lh = geometry(o)
    lx, ly = gx - ox, gy - oy
    rot = o['rotation']
    nw, nh = (lh, lw) if rot in (90, 270) else (lw, lh)  # the panel's own (portrait) size
    # Olo's rotation (clockwise) as wl_output transform: 90 -> _270, 270 -> _90.
    if rot == 0:
        px, py = lx, ly
    elif rot == 90:  # _270: (x, y) -> (y, w - x)
        px, py = nw - ly, lx
    elif rot == 180:
        px, py = nw - lx, nh - ly
    else:  # 270, _90: (x, y) -> (h - y, x)
        px, py = ly, nh - lx
    scale = lambda v, size, lo_hi: round(lo_hi[0] + v / size * (lo_hi[1] - lo_hi[0]))
    return scale(px, nw, panel.x), scale(py, nh, panel.y)


def tracker():
    wins = [w for w in ipc({'type': 'list_windows'})['windows'] if w['app_id'] == 'olo.tracker' and not w['minimized']]
    if not wins:
        sys.exit('Open a Tracker window (Home) first.')
    return wins[0]


def window(wid):
    return next(w for w in ipc({'type': 'list_windows'})['windows'] if w['id'] == wid)


def drag_window(panels, wid, dx, dy):
    w = window(wid)
    o = outputs()[w['output']]
    t = w['tab_frame']
    sx, sy = t['x'] + t['width'] / 2, t['y'] + t['height'] / 2
    steps = 20
    path = [raw_for(panels[o['name']], o, sx + dx * i / steps, sy + dy * i / steps) for i in range(steps + 1)]
    before = w['frame']
    panels[o['name']].drag(path)
    after = window(wid)
    moved = (after['frame']['x'] - before['x'], after['frame']['y'] - before['y'])
    ok = abs(moved[0] - dx) <= 3 and abs(moved[1] - dy) <= 3 and after['output'] == o['name']
    print(f"  {'PASS' if ok else 'FAIL'} drag on {o['name']} ({PANELS[o['name']]}): asked ({dx}, {dy}), window moved {moved}, now on {after['output']}")
    return ok


def main():
    if os.geteuid() != 0:
        sys.exit('Run with sudo: it writes into the touch panels.')
    outs = outputs()
    panels = {name: Panel(dev) for name, dev in PANELS.items() if name in outs}
    for name, p in panels.items():
        o = outs[name]
        print(f"{name}: {p.node} {PANELS[name]}, rotation {o['rotation']}, at {o['position']}, raw x {p.x} y {p.y}")
    wid = tracker()['id']
    results = []
    # The case that broke: a window from the bottom screen to the top one,
    # then dragged again on the top screen.
    for screen in ['DSI-1', 'DSI-2', 'DSI-1', 'DSI-2']:
        ipc({'type': 'move_to_workspace', 'id': wid, 'index': 0, 'output': screen})
        time.sleep(0.4)
        o = outs[screen]
        _, _, lw, lh = geometry(o)
        f = window(wid)['frame']
        # Somewhere it can go: toward the middle of the screen.
        ox, oy = o['position']
        dx = 60 if f['x'] + f['width'] / 2 < ox + lw / 2 else -60
        dy = 30 if f['y'] + f['height'] / 2 < oy + lh / 2 else -30
        results.append(drag_window(panels, wid, dx, dy))
    # The freeze: a finger on each screen at once (each its panel's slot 0),
    # both lifted; touch must still work afterwards.
    if len(panels) == 2:
        top, bottom = panels['DSI-2'], panels['DSI-1']
        for p in (top, bottom):
            p.tracking += 1
            p.emit((EV_ABS, ABS_MT_SLOT, 0), (EV_ABS, ABS_MT_TRACKING_ID, p.tracking), (EV_KEY, BTN_TOUCH, 1),
                   *p.at(sum(p.x) // 2, sum(p.y) // 4))
            time.sleep(0.1)
        time.sleep(0.2)
        for p in (top, bottom):
            p.emit((EV_ABS, ABS_MT_SLOT, 0), (EV_ABS, ABS_MT_TRACKING_ID, -1), (EV_KEY, BTN_TOUCH, 0))
            time.sleep(0.1)
        time.sleep(0.4)
        print('  after a finger on both screens at once:')
        results.append(drag_window(panels, wid, 60 if window(wid)['frame']['x'] < 300 else -60, 0))
    print('touch:', 'all passed' if all(results) else 'FAILED')
    sys.exit(0 if all(results) else 1)


if __name__ == '__main__':
    main()
