"""Check the real application's startup with isolated state and several locales.

Run under dbus-run-session with an available GTK display; no network is required.
"""
import locale
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time


def action(method, *arguments):
    return subprocess.run([
        'gdbus', 'call', '--session', '--dest', 'com.vysp3r.Anthology',
        '--object-path', '/com/vysp3r/Anthology',
        '--method', 'org.gtk.Actions.' + method, *arguments,
    ], capture_output=True, text=True, timeout=3)


def check_startup(executable, selected_locale, check_links=False):
    with tempfile.TemporaryDirectory(prefix='anthology-startup-') as directory:
        env = dict(os.environ, LC_ALL=selected_locale, GTK_A11Y='none',
                   XDG_DATA_HOME=directory + '/data',
                   XDG_CONFIG_HOME=directory + '/config',
                   XDG_CACHE_HOME=directory + '/cache')
        with tempfile.TemporaryFile(mode='w+') as log:
            arguments = [executable]
            if check_links:
                # Both URLs must be rejected locally, without extraction/network.
                arguments.append('https://example.invalid/PRIVATE_LINK')
            app = subprocess.Popen(arguments, env=env, stdout=log, stderr=log)
            try:
                deadline = time.monotonic() + 15
                while time.monotonic() < deadline:
                    if app.poll() is not None:
                        raise AssertionError('Application exited before startup completed')
                    ready = action('Describe', 'close-to-tray')
                    # Enabled only after the library, real player and desktop open.
                    if ready.returncode == 0 and ready.stdout.startswith('((true,'):
                        break
                    log.seek(0)
                    if 'Non-C locale detected' in log.read():
                        raise AssertionError('libmpv rejected the numeric locale')
                    time.sleep(.05)
                else:
                    raise AssertionError('Application startup timed out')
                if check_links:
                    forwarded = subprocess.run([
                        executable, 'https://www.youtube.com/shorts/PRIVATE_SHORTS',
                    ], env=env, capture_output=True, text=True, timeout=10)
                    assert forwarded.returncode == 0, 'Second-instance link delivery failed'
                    output = forwarded.stdout + forwarded.stderr
                    assert 'PRIVATE_' not in output, 'Second-instance output exposed a rejected URL'
                    assert 'does not support opening' not in output.lower(), 'Application rejected URI delivery'
                    assert app.poll() is None, 'Link delivery terminated the primary application'
                action('Activate', 'quit', '[]', '{}').check_returncode()
                assert app.wait(timeout=10) == 0, 'Application shutdown failed'
                if check_links:
                    log.seek(0)
                    output = log.read()
                    assert 'PRIVATE_' not in output, 'Application output exposed a rejected URL'
                    assert 'does not support opening' not in output.lower(), 'URI startup was not handled'
            except Exception:
                log.seek(0)
                sys.stderr.write(log.read())
                raise
            finally:
                if app.poll() is None:
                    app.send_signal(signal.SIGTERM)
                    try:
                        app.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        app.kill()
                        app.wait()
    print(f'Application startup and shutdown passed with {selected_locale}')
    if check_links:
        print('Startup URI delivery, second-instance forwarding and sanitized rejection passed')


if __name__ == '__main__':
    executable = str(Path(sys.argv[1]).resolve())
    candidates = ['C', 'C.UTF-8', 'en_CA.UTF-8', 'en_US.UTF-8',
                  'de_DE.UTF-8', 'fr_FR.UTF-8']
    configured = os.environ.get('LC_ALL') or os.environ.get('LC_NUMERIC') or os.environ.get('LANG')
    if configured and configured not in candidates:
        candidates.append(configured)
    previous = locale.setlocale(locale.LC_NUMERIC)
    available = []
    try:
        for candidate in candidates:
            try:
                locale.setlocale(locale.LC_NUMERIC, candidate)
            except locale.Error:
                continue
            available.append(candidate)
    finally:
        locale.setlocale(locale.LC_NUMERIC, previous)
    for index, candidate in enumerate(available):
        check_startup(executable, candidate, check_links=index == 0)
