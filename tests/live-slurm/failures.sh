#!/bin/bash
# Usage: bash failures.sh start|verify [<workflow>...]
set -eEu
cd "$(dirname "$0")"
action=${1:-}
names=("${@:2}")
if (( ${#names[@]} == 0 )); then
  names=(task-fails task-cancelled cancelled-continue wrapper-killed time-limit)
fi

if [[ "$action" == start ]]; then
  for name in "${names[@]}"; do
    run=$("$name/swf" start 2>/dev/null)
    echo "$name $run"
    # The first controller must be visible as soon as the run starts.
    "$name/swf" status > "$name/status-at-start.txt"
    grep '^Controller:' "$name/status-at-start.txt"
  done
  exit 0
elif [[ "$action" != verify ]]; then
  echo 'Usage: bash failures.sh start|verify [<workflow>...]' >&2
  exit 2
fi

function check {
  local label="$1"
  shift
  if "$@"; then return 0; fi
  echo "  FAILED: $label"
  ok=0
}

# results <directory> <expected file names, sorted>
function results {
  local dir="$1"
  shift
  [[ "$(ls "$dir" | tr '\n' ' ')" == "${*:+$* }" ]]
}

failures=0
for name in "${names[@]}"; do
  run=$(sed -n 's/^id=//p' "$name/swf.d/run/current.swf")
  dir="$name/swf.d/run/$run"
  if ! grep -Eq ' event=(end|error|stop) ' "$dir/history"; then
    echo "$name UNFINISHED"
    failures=$((failures + 1))
    continue
  fi
  job=$(sed -n 's/.* event=submit step=1_probe job=\([0-9]*\) .*/\1/p' "$dir/history")
  "$name/swf" status > "$name/status-at-end.txt"
  failed='' missing='' success='' reason='' ran_after=0
  case "$name" in
    task-fails)
      success="${job}_0 ${job}_2" failed="${job}_1" reason='failed=1' ;;
    task-cancelled)
      success="${job}_0 ${job}_1" missing="${job}_2" reason='failed=0 missing=1' ;;
    cancelled-continue)
      missing="${job}_2" ran_after=1
      after=$(sed -n 's/.* event=submit step=2_after job=\([0-9]*\) .*/\1/p' "$dir/history")
      success="${job}_0 ${job}_1 $after" ;;
    wrapper-killed)
      missing="$job" reason='failed=0 missing=1' ;;
    time-limit)
      failed="$job" reason='failed=1' ;;
  esac
  ok=1
  # The lists are split on purpose: job ids contain no spaces.
  check 'success markers' results "$dir/success" $success
  check 'failure markers' results "$dir/failed" $failed
  check 'missing results' results "$dir/missing" $missing
  if (( ran_after )); then
    check 'next step ran' grep -q '^after ' "$dir/events"
    check 'normal end' grep -q ' event=end ' "$dir/history"
  else
    check 'stop reason' grep -q "reason=step_failed:1_probe $reason\$" "$dir/history"
    check 'next step not submitted' eval '! grep -q "step=2_after" "$dir/history"'
  fi
  [[ "$name" != task-fails ]] || check 'exit code' grep -qx 23 "$dir/failed/$failed"
  [[ "$name" != time-limit ]] || check 'exit code' grep -qx 143 "$dir/failed/$failed"
  check 'payload was interrupted' eval '! grep -qs survived "$dir/events"'
  check 'controller shown at start' \
    grep -Eq '^Controller: job=[0-9]+ (PENDING|CONFIGURING|RUNNING)=1$' "$name/status-at-start.txt"
  if (( ok )); then
    echo "$name PASS"
  else
    echo "$name FAIL: see $dir and $name/log/$run"
    failures=$((failures + 1))
  fi
done
(( failures == 0 ))
