#!/usr/bin/env python3
"""Is the pointer visible everywhere on an external display, in a running Olo
session? Run with sudo; hands off the mouse.

Moves a virtual absolute pointer over a grid and compares the checksum the
display hardware takes of the blended picture (debugfs CRC, planes included)
with the one for the pointer 12 px away, over still wallpaper. Same checksum:
the pointer isn't in the picture. '#' shown, '.' hidden; 'p' / 'f' is whether
the pointer was on a plane or drawn in the frame. A screenshot can't tell.
"""
import fcntl, glob, json, os, re, socket, struct, sys, time

UID = int(os.environ.get('SUDO_UID', os.getuid()))
OUT = sys.argv[1] if len(sys.argv) > 1 else 'DP-1'
DRI = '/sys/kernel/debug/dri/1'


def ipc(request):
    sock = [p for p in glob.glob(f'/run/user/{UID}/olo-wayland-*.sock') if os.path.basename(p).count('-') == 2][-1]
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(20)
        s.connect(sock)
        s.sendall((json.dumps(request) + '\n').encode())
        return json.loads(s.makefile().readline())


def state():
    return open(f'{DRI}/state').read()


def crtc():
    m = re.search(r'connector\[\d+\]: ' + OUT + r'\n\tcrtc=(crtc-\d+)', state())
    return m.group(1) if m else sys.exit(f'{OUT} is not lit')


def cursor_plane(c):
    planes = [b for b in re.split(r'\n(?=\w+\[\d+\]: )', state()) if b.startswith('plane[') and f'\tcrtc={c}\n' in b]
    z = {b.split(':')[0]: (int(re.search(r'normalized-zpos=(\d+)', b).group(1)), re.search(r'crtc-pos=(\S+)', b).group(1)) for b in planes}
    return z


class Pointer:
    def __init__(self):
        self.fd = os.open('/dev/uinput', os.O_WRONLY | os.O_NONBLOCK)
        for req, v in ((0x40045564, 1), (0x40045564, 3), (0x40045565, 0x110), (0x40045567, 0), (0x40045567, 1)):
            fcntl.ioctl(self.fd, req, v)
        os.write(self.fd, struct.pack('80sHHHHI', b'olo-cursor-test', 3, 1, 1, 1, 0) + struct.pack('64i', *([65535] * 2 + [0] * 62)) + bytes(64 * 4 * 3))
        fcntl.ioctl(self.fd, 0x5501)
        time.sleep(1.5)

    def to(self, fx, fy):
        for t, c, v in ((3, 0, round(fx * 65535)), (3, 1, round(fy * 65535)), (0, 0, 0)):
            os.write(self.fd, struct.pack('llHHi', 0, 0, t, c, v))


def crc(path):
    """A checksum seen on two frames running, after the pointer settled."""
    time.sleep(0.12)
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    try:
        last, end = None, time.time() + 2
        while time.time() < end:
            try:
                for line in os.read(fd, 4096).decode().replace('\0', '').splitlines():
                    v = tuple(line.split()[1:])
                    if not v:
                        continue
                    if v == last:
                        return v
                    last = v
            except BlockingIOError:
                time.sleep(0.01)
        return last
    finally:
        os.close(fd)


c = crtc()
rects = {}
for o in ipc({'type': 'outputs'})['outputs']:
    if not o['current_mode'] or o['off']:
        continue
    w, h = o['current_mode']['width'] / o['scale'], o['current_mode']['height'] / o['scale']
    rects[o['name']] = (*o['position'], *((h, w) if o['rotation'] in (90, 270) else (w, h)))
X0, Y0, W, H = rects[OUT]
LEFT, TOP = min(r[0] for r in rects.values()), min(r[1] for r in rects.values())
ALLW, ALLH = max(r[0] + r[2] for r in rects.values()) - LEFT, max(r[1] + r[3] for r in rects.values()) - TOP
X0, Y0 = X0 - LEFT, Y0 - TOP
p = Pointer()
try:
    src = 'auto'
    open(f'{DRI}/{c}/crc/control', 'w').write(src)
    data = f'{DRI}/{c}/crc/data'
    hidden = 0
    for y in [H * (i + .5) / 9 for i in range(9)]:
        row = ''
        for x in [W * (i + .5) / 16 for i in range(16)]:
            p.to((X0 + x) / ALLW, (Y0 + y) / ALLH)
            a = crc(data)
            n = len(cursor_plane(c))
            p.to((X0 + x + 12) / ALLW, (Y0 + y) / ALLH)
            b = crc(data)
            row += ('#' if a != b else '.') + ('p' if n > 1 else 'f') + ' '
            hidden += a == b
        print(row, flush=True)
    p.to((X0 + W * .3) / ALLW, (Y0 + H * .3) / ALLH)
    time.sleep(.3)
    print('planes (zpos, place) with the pointer at 30%,30%:', cursor_plane(c), 'crc sample', crc(data))
    print('hidden at', hidden, 'of 144 points')
finally:
    os.close(p.fd)
sys.exit(1 if hidden else 0)
