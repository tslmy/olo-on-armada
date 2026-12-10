#!/usr/bin/env python3
"""The AYN Thor's display layout for Olo, as Armada's Plasma has it: both
panels turned to landscape (KWin's Rotated270, Olo's 90° clockwise), the top
screen (DSI-2) the main one, the bottom screen (DSI-1) centred under it.

Fills in only what isn't set (a layout changed in Preferences ▸ Displays
stays), unless --force. Through the running app server's IPC when Olo is up,
else in ~/.config/olo/app_server.json for its next start. Run as the user.
"""
import glob
import json
import os
import socket
import sys

TOP, BOTTOM = 'DSI-2', 'DSI-1'
NATIVE = {TOP: (1080, 1920), BOTTOM: (1080, 1240)}  # portrait, as the panels are
ROTATION = 90
SCALE = 2.0


def ipc_path():
    socks = [p for p in glob.glob(f'/run/user/{os.getuid()}/olo-wayland-*.sock') if os.path.basename(p).count('-') == 2]
    return sorted(socks)[-1] if socks else None


def ipc(path, request):
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(20)
        s.connect(path)
        s.sendall((json.dumps(request) + '\n').encode())
        return json.loads(s.makefile().readline())


def layout(display, force):
    """Change `display` (Settings.display) in place; say whether it changed."""
    outputs = display.setdefault('outputs', {})
    scale = display.get('scale') or SCALE
    def logical(name):
        w, h = NATIVE[name]
        s = (outputs.get(name) or {}).get('scale') or scale
        return h / s, w / s  # turned: landscape
    top_w, top_h = logical(TOP)
    bottom_w, _ = logical(BOTTOM)
    want = {
        TOP: {'rotation': ROTATION, 'position': [0, 0]},
        BOTTOM: {'rotation': ROTATION, 'position': [round((top_w - bottom_w) / 2), round(top_h)]},
    }
    changed = False
    for name, values in want.items():
        entry = outputs.get(name) or {}
        for key, value in values.items():
            if force or entry.get(key) is None:
                changed |= entry.get(key) != value
                entry[key] = value
        outputs[name] = entry
    if force or not display.get('main'):
        changed |= display.get('main') != TOP
        display['main'] = TOP
    return changed


def main():
    force = '--force' in sys.argv
    path = ipc_path()
    if path:
        names = {o['name'] for o in ipc(path, {'type': 'outputs'})['outputs']}
        if not {TOP, BOTTOM} <= names:
            sys.exit(f'Olo shows {sorted(names)}, not the Thor\'s {TOP} and {BOTTOM}; nothing changed.')
        settings = ipc(path, {'type': 'get_settings'})['settings']
        if layout(settings['display'], force):
            reply = ipc(path, {'type': 'set_settings', 'settings': settings})
            print('displays: set in the running session:', reply.get('type'))
        else:
            print('displays: already set')
        return
    config = os.path.join(os.environ.get('XDG_CONFIG_HOME') or os.path.expanduser('~/.config'), 'olo', 'app_server.json')
    try:
        with open(config) as f:
            settings = json.load(f)
    except FileNotFoundError:
        settings = {}
    if layout(settings.setdefault('display', {}), force):
        os.makedirs(os.path.dirname(config), exist_ok=True)
        tmp = config + '.olo-on-armada'
        with open(tmp, 'w') as f:
            json.dump(settings, f, indent=2)
        os.replace(tmp, config)
        print(f'displays: set in {config} (for the next Olo login)')
    else:
        print('displays: already set')


if __name__ == '__main__':
    main()
