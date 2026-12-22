"""Optional Linux hardware probe. Run each decoder in a fresh GTK process."""
import argparse
import json
import statistics
import subprocess
import tempfile
import time
from pathlib import Path


def run(binary, clip, mode, devices):
    peak = None
    rss = []
    engines = {}
    with tempfile.TemporaryFile() as output, subprocess.Popen(
            [binary, '--mode', mode, clip], stdout=output) as child:
        proc = Path('/proc') / str(child.pid)
        start = time.monotonic()
        try:
            while child.poll() is None:
                if time.monotonic() - start > 150:
                    raise TimeoutError(mode)
                try:
                    for line in (proc / 'status').read_text().splitlines():
                        if line.startswith('VmRSS:'):
                            rss.append(int(line.split()[1]))
                        if line.startswith('VmHWM:'):
                            peak = max(peak or 0, int(line.split()[1]))
                    # One DRM client can own multiple file descriptors.
                    for info in (proc / 'fdinfo').iterdir():
                        try:
                            fields = dict(line.split(':', 1) for line in info.read_text().splitlines() if ':' in line)
                        except OSError:
                            continue
                        if 'drm-client-id' not in fields:
                            continue
                        for key, value in fields.items():
                            if key.startswith('drm-engine-') and value.endswith(' ns'):
                                client = (fields.get('drm-pdev'), fields['drm-client-id'], key)
                                engines[client] = max(engines.get(client, 0), int(value.split()[0]))
                except OSError:
                    pass
                time.sleep(0.1)
        finally:
            if child.poll() is None:
                child.kill()
        if child.returncode:
            raise subprocess.CalledProcessError(child.returncode, binary)
        output.seek(0)
        report = json.load(output)
    row = report['runs'][0]
    row['renderer'] = report['renderer']
    row['viewport'] = [report['viewport_width'], report['viewport_height']]
    return summarize(row, peak, rss, engines, devices)


def summarize(row, peak, rss, engines, devices=None):
    row['peak_kib'] = peak
    row['middle_rss_kib'] = statistics.median(rss[len(rss)//4:3*len(rss)//4]) if len(rss) >= 2 else None
    intervals = sorted(row.pop('presentation_intervals_us'))
    for prefix, samples in [('presentation', intervals), ('frame_clock', sorted(row.pop('frame_clock_intervals_us', [])))]:
        if samples:
            row[prefix + '_median_us'] = statistics.median(samples)
            row[prefix + '_p95_us'] = samples[(95 * len(samples) + 99) // 100 - 1]
            row[prefix + '_over_33334_us'] = sum(value > 33334 for value in samples)
            row[prefix + '_nonpositive'] = sum(value <= 0 for value in samples)
    if intervals:
        row['interval_count'] = len(intervals)
    row['drm_engine_seconds'] = {}
    # Keep devices distinct without publishing PCI addresses or client IDs.
    if devices is None:
        devices = {}
    for (device, _, key), ns in engines.items():
        label = devices.setdefault(device, f'gpu{len(devices)}') if device else 'unknown'
        totals = row['drm_engine_seconds'].setdefault(label, {})
        totals[key] = totals.get(key, 0) + ns / 1e9
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('binary', type=Path)
    parser.add_argument('clip', type=Path)
    parser.add_argument('--rounds', type=int, default=10)
    parser.add_argument('--also', type=Path, action='append', default=[], help='additional measurement binary')
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error('expected at least one measured round')
    binaries = [path.resolve() for path in [args.binary, *args.also]]
    devices = {}
    for round_id, mode, index in schedule(len(binaries), args.rounds):
        row = run(binaries[index], args.clip.resolve(), mode, devices)
        print(json.dumps(dict(round=round_id, build=index, **row)), flush=True)


def schedule(count, rounds):
    modes = ['software', 'copy', 'auto']
    for round_id in range(-1, rounds):
        for i in range(len(modes)):
            mode = modes[(i + max(0, round_id)) % len(modes)]
            for j in range(count):
                yield round_id, mode, (max(0, round_id) - i + j) % count


if __name__ == '__main__':
    main()
