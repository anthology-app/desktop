"""Optional Linux hardware probe. Run each decoder in a fresh GTK process."""
import argparse
import json
import statistics
import subprocess
import tempfile
import time
from pathlib import Path


def run(binary, clip, mode):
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
    return summarize(row, peak, rss, engines)


def summarize(row, peak, rss, engines):
    row['peak_kib'] = peak
    row['middle_rss_kib'] = statistics.median(rss[len(rss)//4:3*len(rss)//4]) if len(rss) >= 2 else None
    intervals = sorted(row.pop('presentation_intervals_us'))
    if intervals:
        row['presentation_median_us'] = statistics.median(intervals)
        row['presentation_p95_us'] = intervals[(95 * len(intervals) + 99) // 100 - 1]
        row['interval_count'] = len(intervals)
    row['drm_engine_seconds'] = {}
    for (device, _, key), ns in engines.items():
        totals = row['drm_engine_seconds'].setdefault((device or 'unknown').strip(), {})
        totals[key] = totals.get(key, 0) + ns / 1e9
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('binary', type=Path)
    parser.add_argument('clip', type=Path)
    args = parser.parse_args()
    modes = ['software', 'copy', 'auto']
    for round_id in range(-1, 3):
        for mode in modes:
            row = run(args.binary.resolve(), args.clip.resolve(), mode)
            print(json.dumps(dict(round=round_id, **row)), flush=True)
        if round_id >= 0:
            modes = modes[1:] + modes[:1]


if __name__ == '__main__':
    main()
