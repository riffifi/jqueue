#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
ject_bin="${JECT_BIN:-ject}"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT HUP INT TERM
jobs=96
"$ject_bin" examples/worker.ject "$dir/jobs.sqlite3" seed "$jobs" >/dev/null
"$ject_bin" examples/worker.ject "$dir/jobs.sqlite3" drain 8 >"$dir/one.json" &
one=$!
"$ject_bin" examples/worker.ject "$dir/jobs.sqlite3" drain 8 >"$dir/two.json" &
two=$!
status=0
wait "$one" || status=1
wait "$two" || status=1
test "$status" -eq 0
"$ject_bin" examples/worker.ject "$dir/jobs.sqlite3" stats >"$dir/stats.json"
python3 - "$dir" "$jobs" <<'PY'
import json
import pathlib
import sys

directory, jobs = pathlib.Path(sys.argv[1]), int(sys.argv[2])
one = json.loads((directory / "one.json").read_text())["processed"]
two = json.loads((directory / "two.json").read_text())["processed"]
counts = json.loads((directory / "stats.json").read_text())
assert one and two, (len(one), len(two))
assert sorted(one + two) == list(range(1, jobs + 1)), (one, two)
assert counts == {"completed": jobs, "dead": 0, "expired": 0, "leased": 0, "queued": 0}, counts
print(f"Completed {jobs} distinct jobs across two worker processes ({len(one)} + {len(two)}), no duplicate claims")
PY
