"""Validate exported iPad runs and summarize raw frames without third-party packages."""

import argparse
import csv
import json
import math
from pathlib import Path
from statistics import mean, median


def metrics(frames):
    ordered = sorted(frames)
    count = len(ordered)
    return {
        'frames': count,
        'wall_s': sum(frames) / 1000,
        'fps': 1000 / mean(frames),
        'p50_ms': ordered[math.ceil(count * .50) - 1],
        'p95_ms': ordered[math.ceil(count * .95) - 1],
        'p99_ms': ordered[math.ceil(count * .99) - 1],
        'max_ms': ordered[-1],
        'over_25_ms': sum(x > 25 for x in frames),
        'over_33_33_ms': sum(x > 1000 / 30 for x in frames),
        'over_50_ms': sum(x > 50 for x in frames),
    }


def validate(run):
    if run['status'] != 'complete':
        raise ValueError(run['status'])
    if run['debug'] or run['resized'] or run['zero_draws']:
        raise ValueError('debug, resized or zero draw calls')
    frames = run['frame_ms']
    if not frames or not all(math.isfinite(x) and x > 0 for x in frames):
        raise ValueError('invalid frame times')
    stats = metrics(frames)
    if run['frames'] != len(frames) or run['wall_s'] < (170 if run['run'] == 'long' else 12):
        raise ValueError('truncated run')
    for key in ('wall_s', 'fps', 'p95_ms', 'p99_ms', 'max_ms'):
        if not math.isclose(stats[key], run['mean_fps' if key == 'fps' else key], abs_tol=.00001):
            raise ValueError('inconsistent ' + key)
    for snap in (run['start'], run['end']):
        if snap['stations'] != 6 or snap['turrets'] != 72 or snap['camera_mode'] != 0:
            raise ValueError('unexpected battle or camera')
        if not snap['reinforcing'] or snap['reinforcement_mode'] != 'replace' or snap['isolate']:
            raise ValueError('incompatible reinforcement or isolation settings')
    if run['start']['zoom'] != run['end']['zoom'] or run['start']['position'] != run['end']['position']:
        raise ValueError('camera changed')
    if run['start']['overlay'] != run['end']['overlay']:
        raise ValueError('overlay changed')
    if len(run['timeline']) != int(run['wall_s']):
        raise ValueError('invalid timeline')
    prev = 0
    elapsed = 0
    for i, point in enumerate(run['timeline'], 1):
        end = point['frames']
        if not prev < end <= len(frames) or not i <= point['s'] < i + 1:
            raise ValueError('invalid second boundary')
        elapsed += sum(frames[prev:end]) / 1000
        if not math.isclose(elapsed, point['s'], abs_tol=.00001):
            raise ValueError('timeline and raw frames disagree')
        prev = end
    return stats


def buckets(name, run):
    # Include a whole frame in the interval where it started, including the final partial bucket.
    frames = run['frame_ms']
    points = run['timeline']
    left = 0
    elapsed = 0
    for start in range(0, int(run['wall_s']), 15):
        right = left
        while right < len(frames) and elapsed < (start + 15) * 1000:
            elapsed += frames[right]
            right += 1
        samples = [p for p in points if left < p['frames'] <= right]
        if samples and right > left:
            yield {'run': name, 'start_s': start, **metrics(frames[left:right]),
                   'ships_min': min(p['ships'] for p in samples),
                   'ships_peak': max(p['ships'] for p in samples),
                   'projectiles_peak': max(p['projectiles'] for p in samples),
                   'mean_draws': mean(p['draws'] for p in samples),
                   'mean_process_ms': mean(p['process_ms'] for p in samples),
                   'mean_physics_ms': mean(p['physics_ms'] for p in samples)}
        left = right


def write_csv(path, rows):
    with path.open('w', encoding='utf-8-sig', newline='') as file:
        writer = csv.DictWriter(file, fieldnames=list(rows[0]))
        writer.writeheader()
        for row in rows:
            writer.writerow({k: round(v, 5) if isinstance(v, float) else v for k, v in row.items()})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    args = parser.parse_args()
    rows, intervals, seconds = [], [], []
    seen = set()
    cohort = None
    for path in sorted(args.folder.glob('*.json')):
        try:
            run = json.loads(path.read_text())
            stats = validate(run)
            config = tuple(run[k] for k in ('model', 'os_version', 'engine', 'window', 'renderer',
                                             'refresh_hz', 'vsync', 'max_fps', 'muted', 'audio', 'seed'))
            config += (run['start']['overlay'], run['start']['zoom'], run['start']['position'])
            if cohort is not None and cohort != config:
                raise ValueError('mixed test configurations')
            cohort = config
            if run['utc'] in seen:
                raise ValueError('duplicate UTC')
            seen.add(run['utc'])
        except (KeyError, ValueError, TypeError) as exc:
            raise SystemExit(f'{path.name}: {exc}') from exc
        rows.append({'run': path.stem, 'mode': run['run'], 'utc': run['utc'], 'viewport': run['viewport'],
                     **stats, 'dead_end': run['end']['dead_ships'], 'spawned_end': run['end']['spawned_ships'],
                     'peak_projectiles': max(p['projectiles'] for p in run['timeline'])})
        intervals.extend(buckets(path.stem, run))
        seconds.extend({'run': path.stem, **p} for p in run['timeline'])
    if not rows:
        raise SystemExit('No JSON files')
    rows.sort(key=lambda row: row['utc'])
    write_csv(args.folder / 'summary.csv', rows)
    write_csv(args.folder / 'buckets.csv', intervals)
    write_csv(args.folder / 'seconds.csv', seconds)
    for mode in sorted({r['mode'] for r in rows}):
        group = [r for r in rows if r['mode'] == mode]
        print(mode, len(group), {k: round(median(r[k] for r in group), 3)
                                 for k in ('fps', 'p95_ms', 'p99_ms', 'max_ms')})


if __name__ == '__main__':
    main()
