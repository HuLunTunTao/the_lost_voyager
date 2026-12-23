#!/bin/bash
set -euo pipefail

device=${1:?用法: bash tools/collect_ipad_showcase.sh 设备标识 [Bundle-ID]}
bundle=${2:-com.hultuntao.thelostvoyager.ipad}
cd "$(dirname "$0")/.."
mkdir -p .godot/perf_runs
out=$(mktemp -d "$PWD/.godot/perf_runs/ipad-$(date +%Y%m%d-%H%M%S).XXXXXX")
xcrun devicectl device copy from --device "$device" --domain-type appDataContainer \
    --domain-identifier "$bundle" --source Documents/showcase_results --destination "$out/results"
echo "回收目录：$out"
python3 - "$out" <<'PY'
import json
import sys
from pathlib import Path

count = 0
for path in sorted(Path(sys.argv[1]).rglob('*.json')):
    try:
        data = json.loads(path.read_text())
        if data.get('test') != 'space_showcase_manual':
            continue
        if data['status'] != 'complete':
            print(path.name, data['status'])
            continue
        print(f"{path.name}  {data['model']}  {data['mean_fps']:.2f} FPS  "
              f"P95 {data['p95_ms']:.2f} ms  P99 {data['p99_ms']:.2f} ms")
        count += 1
    except (ValueError, KeyError, TypeError, AttributeError) as error:
        print(path.name, error, file=sys.stderr)
if not count:
    sys.exit('没有可用的完整短测结果')
PY
