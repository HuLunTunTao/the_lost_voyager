"""Launch independent iPad Release samples and keep only new results from each launch."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--bundle', default='com.hultuntao.thelostvoyager.ipad')
    parser.add_argument('runs', nargs='+', choices=['keep', 'expand', 'long'])
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2] / '.godot/perf_runs'
    root.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='ipad-', dir=root))
    print(output, flush=True)
    device = ['--device', args.device]
    ctl = ['xcrun', 'devicectl', 'device']
    domain = ['--domain-type', 'appDataContainer', '--domain-identifier', args.bundle]

    def collect(dest):
        subprocess.run(ctl + ['copy', 'from', *device, *domain, '--source', 'Documents/showcase_results',
                              '--destination', str(dest)], check=True)
        return {p.name: p for p in dest.rglob('*.json')}

    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        # A fresh installation creates the directory only after its first completed run.
        listing = folder / 'listing.json'
        subprocess.run(ctl + ['info', 'files', *device, *domain, '--subdirectory', 'Documents',
                              '--json-output', str(listing)], check=True, stdout=subprocess.DEVNULL)
        previous = set(collect(folder / 'initial')) if 'showcase_results' in listing.read_text() else set()
        for i, mode in enumerate(args.runs, 1):
            label = f'{i:02d}-{mode}'
            env = json.dumps({'SHOWCASE_RUN': mode, 'AUTOMATED_TEST_MUTE_AUDIO': '1'})
            print(label, flush=True)
            with (output / f'{label}.log').open('wb') as log:
                subprocess.run(ctl + ['process', 'launch', *device, '--terminate-existing',
                                      '--environment-variables', env, args.bundle], check=True,
                               stdout=log, stderr=subprocess.STDOUT)
            # Release builds may suppress stdout. Keep the device undisturbed for the full sample.
            time.sleep((180 if mode == 'long' else 15) + 10)
            files = collect(folder / label)
            fresh = files.keys() - previous
            if len(fresh) != 1:
                raise SystemExit(f'{label}: expected one new file, found {len(fresh)}; check device')
            source = files[fresh.pop()]
            target = output / f'{label}.json'
            target.write_bytes(source.read_bytes())
            result = json.loads(target.read_text())
            if result.get('run') != mode or result.get('status') != 'complete':
                raise SystemExit(f'{target}: incorrect mode or interrupted')
            print(f"{result['mean_fps']:.2f} FPS, P95 {result['p95_ms']:.2f} ms", flush=True)
            previous = set(files)
    print(f'python3 tools/testing/ipad_showcase.py {output}')


if __name__ == '__main__':
    main()
