#!/bin/bash
set -eEu
cd "${1:-$(dirname "$0")}"
trap 'echo "$name failed at line $LINENO; inspect $name/swf status and the run logs" >&2' ERR
for name in cleanup notice; do
  run=$(sed -n 's/^id=//p' "$name/swf.d/run/current.swf")
  dir="$name/swf.d/run/$run"
  for ((i=0;i<150;i++)); do
    if grep -Eq 'event=(end|error|stop) ' "$dir/history"; then break; fi
    sleep 1
  done
  echo "$name: $run"
  job=$(< "$dir/ready")
  cat "$dir/events" "$dir/history" "$name/log/$run"/1_probe*.out
  if [[ "$name" == cleanup ]]; then
    grep -q '^TERM ' "$dir/events"
    grep -qx gone "$dir/events"
    grep -q '^cleanup complete ' "$dir/events"
    grep -qx 143 "$dir/failed/$job"
    grep -q 'reason=step_failed:1_probe' "$dir/history"
    if grep -q 'step=2_after' "$dir/history"; then
      echo "Unexpected submission after termination" >&2
      exit 1
    fi
  else
    grep -q '^USR1 ' "$dir/events"
    grep -q '^USR2 ' "$dir/events"
    grep -qx continued "$dir/events"
    grep -q '^after ' "$dir/events"
    grep -q 'event=end' "$dir/history"
    [[ -d "$dir/failed" && -z $(ls -A "$dir/failed") ]]
  fi
  echo "$name PASS"
done
