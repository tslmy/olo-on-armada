#!/usr/bin/env python3
"""Olo's automatic locking: `off` or `on`. Run as the user.

Armada logs in automatically and Olo's lock screen has no on-screen keyboard,
so on a handheld a lock that comes by itself (the display turning off, the
screen saver, being away) can only be undone with a keyboard. `off` turns
those off; locking by hand (Deskbar's Lock) still works. Through the running
app server's IPC when Olo is up, else in ~/.config/olo/app_server.json.
"""
import glob
import json
import os
import socket
import sys

WANT = {'off': {'power': {'lock_on_display_off': False, 'lock_when_away_seconds': 0}, 'screen_saver': {'lock': False}},
        'on': {'power': {'lock_on_display_off': True}}}


def ipc(path, request):
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(20)
        s.connect(path)
        s.sendall((json.dumps(request) + '\n').encode())
        return json.loads(s.makefile().readline())


def apply(settings, want):
    changed = False
    for section, values in want.items():
        part = settings.setdefault(section, {})
        for key, value in values.items():
            changed |= part.get(key) != value
            part[key] = value
    return changed


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ''
    if mode not in WANT:
        sys.exit('usage: olo-auto-lock.py off|on')
    socks = [p for p in glob.glob(f'/run/user/{os.getuid()}/olo-wayland-*.sock') if os.path.basename(p).count('-') == 2]
    if socks:
        path = sorted(socks)[-1]
        settings = ipc(path, {'type': 'get_settings'})['settings']
        if apply(settings, WANT[mode]):
            print(f'auto-lock {mode}: set in the running session:', ipc(path, {'type': 'set_settings', 'settings': settings}).get('type'))
        else:
            print(f'auto-lock: already {mode}')
        return
    config = os.path.join(os.environ.get('XDG_CONFIG_HOME') or os.path.expanduser('~/.config'), 'olo', 'app_server.json')
    try:
        with open(config) as f:
            settings = json.load(f)
    except FileNotFoundError:
        settings = {}
    if apply(settings, WANT[mode]):
        os.makedirs(os.path.dirname(config), exist_ok=True)
        with open(config + '.tmp', 'w') as f:
            json.dump(settings, f, indent=2)
        os.replace(config + '.tmp', config)
        print(f'auto-lock {mode}: set in {config}')
    else:
        print(f'auto-lock: already {mode}')


if __name__ == '__main__':
    main()
