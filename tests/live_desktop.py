"""Opt-in real desktop/provider check; all app state and downloads are temporary."""
import argparse
import json
import os
import pathlib
import signal
import sqlite3
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--live', action='store_true', help='contact public providers and use the running Hyprland/Quickshell session')
parser.add_argument('--no-host', action='store_true', help='check normal close on a private session bus without a tray; no network')
parser.add_argument('--build-dir', default='build')
args = parser.parse_args()
if not args.live and not args.no_host:
    parser.error('pass --live or --no-host to enable a desktop check')
root = pathlib.Path(__file__).resolve().parents[1]
build = (root / args.build_dir).resolve()
probe = None
def run(*args):
    return subprocess.run(args, capture_output=True, text=True, check=True, timeout=10).stdout

def dbus(dest, path, method, *args):
    return run('gdbus', 'call', '--session', '--dest', dest, '--object-path', path, '--method', method, '--', *args)

def number_property(name):
    result = dbus('org.mpris.MediaPlayer2.Anthology', '/org/mpris/MediaPlayer2',
                  'org.freedesktop.DBus.Properties.Get', 'org.mpris.MediaPlayer2.Player', name)
    return float(result.split('<')[1].split('>')[0].removeprefix('int64 '))


def ipc(method, *params):
    return run('qs', 'ipc', '--pid', str(probe.pid), 'call', 'anthologyCheck', method, *params).strip()

def descendants(pid):
    # Record process start times as well as PIDs to avoid mistaking PID reuse for a leak.
    found = {pid: None}
    pending = [pid]
    while pending:
        parent = pending.pop()
        for status in pathlib.Path('/proc').glob('[0-9]*/stat'):
            try:
                fields = status.read_text().rsplit(')', 1)[1].split()
                child = int(status.parent.name)
                if int(fields[1]) == parent and child not in found:
                    found[child] = fields[19]
                    pending.append(child)
            except (OSError, ValueError, IndexError):
                pass
    found.pop(pid)
    return found

def still_running(processes):
    for pid, start in processes.items():
        try:
            fields = pathlib.Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()
            if fields[19] == start and fields[0] != 'Z':
                return True
        except (OSError, IndexError):
            pass
    return False

def clients(pid):
    return [c for c in json.loads(run('hyprctl', 'clients', '-j')) if c['pid'] == pid]

def wait_for(check, seconds=6):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if check(): return
        time.sleep(.05)
    raise AssertionError('Desktop condition timed out')

def check_without_host():
    names = run('gdbus', 'call', '--session', '--dest', 'org.freedesktop.DBus', '--object-path',
                '/org/freedesktop/DBus', '--method', 'org.freedesktop.DBus.ListNames')
    assert 'org.kde.StatusNotifierWatcher' not in names, 'Run --no-host under dbus-run-session'
    with tempfile.TemporaryDirectory(prefix='anthology-no-tray-') as state:
        env = dict(os.environ, XDG_DATA_HOME=state, GDK_BACKEND='wayland')
        for turn in range(3):
            with tempfile.TemporaryFile() as log:
                app = subprocess.Popen([str(build / 'src/anthology')], env=env, stdout=log, stderr=log)
                try:
                    def ready():
                        try:
                            return 'true' in dbus('com.vysp3r.Anthology', '/com/vysp3r/Anthology',
                                'org.gtk.Actions.Describe', 'close-to-tray') and len(clients(app.pid)) == 1
                        except subprocess.CalledProcessError:
                            return False
                    wait_for(ready)
                    time.sleep(.5)
                    if turn == 1:
                        dbus('com.vysp3r.Anthology', '/com/vysp3r/Anthology', 'org.gtk.Actions.SetState',
                             'close-to-tray', '<true>', '{}')
                        time.sleep(.1)
                    if turn == 2:
                        with sqlite3.connect(pathlib.Path(state, 'anthology/library.sqlite3')) as db:
                            assert db.execute("SELECT value FROM settings WHERE id='close_to_tray'").fetchone()[0] == 'true'
                    address = clients(app.pid)[0]['address']
                    run('hyprctl', 'dispatch', f'hl.dsp.window.close({{ window = "address:{address}" }})')
                    assert app.wait(timeout=9) == 0
                finally:
                    if app.poll() is None:
                        app.send_signal(signal.SIGTERM)
                        app.wait(timeout=10)
    print('Without a tray host, close quits with the default preference, when enabled, and after restart.')


if args.no_host:
    check_without_host()
    raise SystemExit(0)


with tempfile.TemporaryDirectory(prefix='anthology-stage8-app-') as state:
    env = dict(os.environ, XDG_DATA_HOME=state, GDK_BACKEND='wayland')
    pathlib.Path(state, 'anthology').mkdir()
    run(str(build / 'tests/seed-desktop'), '--live', state)
    # Refuse to control an existing user's app.
    names = run('gdbus', 'call', '--session', '--dest', 'org.freedesktop.DBus', '--object-path',
                '/org/freedesktop/DBus', '--method', 'org.freedesktop.DBus.ListNames')
    assert 'com.vysp3r.Anthology' not in names, 'Quit the existing Anthology instance first'
    with tempfile.TemporaryFile(mode='w+') as log:
        app = subprocess.Popen([str(build / 'src/anthology')], env=env, stdout=log, stderr=log)
        try:
            def ready():
                try:
                    actions = dbus('com.vysp3r.Anthology', '/com/vysp3r/Anthology', 'org.gtk.Actions.Describe', 'close-to-tray')
                    return 'true' in actions and len(clients(app.pid)) == 1
                except Exception: return False
            wait_for(ready)
            time.sleep(.5)
            tray = f'org.kde.StatusNotifierItem-{app.pid}-1'
            result = dbus('org.kde.StatusNotifierWatcher', '/StatusNotifierWatcher', 'org.freedesktop.DBus.Properties.GetAll', 'org.kde.StatusNotifierWatcher')
            assert tray in result
            print('Quickshell watcher registered Anthology.')
            probe = subprocess.Popen(['qs', '-p', str(root / 'tests/quickshell_desktop.qml')],
                                     stdout=log, stderr=log)
            def probe_ready():
                try:
                    return ipc('ready') == 'true' and 'Show Anthology|Play/Pause|Quit' == ipc('menuLabels')
                except subprocess.CalledProcessError:
                    return False
            wait_for(probe_ready)
            assert ipc('title') == 'Public desktop playback sample'
            print('Quickshell loaded Anthology metadata and all three native menu entries.')
            playback = subprocess.Popen(['gdbus', 'call', '--session', '--dest', 'org.mpris.MediaPlayer2.Anthology',
                '--object-path', '/org/mpris/MediaPlayer2', '--method', 'org.mpris.MediaPlayer2.Player.Play'],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            assert playback.wait(timeout=55) == 0
            def playing():
                return "'Playing'" in dbus('org.mpris.MediaPlayer2.Anthology', '/org/mpris/MediaPlayer2',
                    'org.freedesktop.DBus.Properties.Get', 'org.mpris.MediaPlayer2.Player', 'PlaybackStatus')
            wait_for(playing, 35)
            def position():
                result = dbus('org.mpris.MediaPlayer2.Anthology', '/org/mpris/MediaPlayer2',
                    'org.freedesktop.DBus.Properties.Get', 'org.mpris.MediaPlayer2.Player', 'Position')
                return int(result.split('int64 ')[1].split('>')[0])
            wait_for(lambda: position() > 1000000, 30)
            ipc('configure')
            wait_for(lambda: abs(number_property('Rate') - 1.25) < 0.001)
            wait_for(lambda: abs(number_property('Volume') - 0.35) < 0.001)
            wait_for(lambda: ipc('playing') == 'true')
            ipc('toggle')
            wait_for(lambda: not playing() and ipc('playing') == 'false')
            ipc('toggle')
            wait_for(lambda: playing() and ipc('playing') == 'true')
            print('Quickshell Play/Pause controls real libmpv playback.')
            dbus('com.vysp3r.Anthology', '/com/vysp3r/Anthology', 'org.gtk.Actions.SetState', 'close-to-tray', '<true>', '{}')
            time.sleep(.15)
            address = clients(app.pid)[0]['address']
            run('hyprctl', 'dispatch', f'hl.dsp.window.close({{ window = "address:{address}" }})')
            wait_for(lambda: not clients(app.pid))
            assert app.poll() is None
            print('Close hides the window and keeps the app alive.')
            before = position()
            time.sleep(.6)
            assert position() > before and playing()
            ipc('restore')
            wait_for(lambda: len(clients(app.pid)) == 1)
            print('Playback continues while hidden; Quickshell tray activation restores the window.')
            second = subprocess.run([str(build / 'src/anthology')], env=env, timeout=5, capture_output=True)
            assert second.returncode == 0 and len(clients(app.pid)) == 1
            print('Second launch activates the same instance.')
            address = clients(app.pid)[0]['address']
            run('hyprctl', 'dispatch', f'hl.dsp.window.close({{ window = "address:{address}" }})')
            wait_for(lambda: not clients(app.pid))
            dbus('org.mpris.MediaPlayer2.Anthology', '/org/mpris/MediaPlayer2', 'org.mpris.MediaPlayer2.Raise')
            wait_for(lambda: len(clients(app.pid)) == 1)
            print('MPRIS Raise restores the hidden window.')
            # Quit while a new resolver and any pending download descendants are active.
            next_call = subprocess.Popen(['gdbus', 'call', '--session', '--dest', 'org.mpris.MediaPlayer2.Anthology',
                '--object-path', '/org/mpris/MediaPlayer2', '--method', 'org.mpris.MediaPlayer2.Player.Next'],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            wait_for(lambda: bool(descendants(app.pid)))
            owned = descendants(app.pid)
            assert owned
            start = time.monotonic()
            ipc('menuAction', '2')
            assert app.wait(timeout=9) == 0
            print(f'Quickshell tray Quit exited cleanly in {time.monotonic()-start:.2f}s.')
            next_call.wait(timeout=3)
            wait_for(lambda: not still_running(owned))
            print('No recorded helper, extraction, or runtime descendant remains running.')
            with sqlite3.connect(pathlib.Path(state, 'anthology/library.sqlite3')) as db:
                assert db.execute('PRAGMA integrity_check').fetchone()[0] == 'ok'
                assert db.execute("SELECT value FROM settings WHERE id='close_to_tray'").fetchone()[0] == 'true'
            print('SQLite state flushed and remains valid.')
        finally:
            if probe is not None:
                probe.terminate()
                probe.wait(timeout=5)
            if app.poll() is None:
                app.send_signal(signal.SIGTERM)
                app.wait(timeout=10)
