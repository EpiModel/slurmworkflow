#!/bin/bash
set -eu
cd "$(dirname "$0")"
name=${1:-}
case "$name" in
  notice) signal=USR2 ;;
  cleanup) signal=TERM ;;
  *) echo "Usage: bash run.sh notice|cleanup" >&2; exit 2 ;;
esac
"$name/swf" check
run=$("$name/swf" start)
dir="$name/swf.d/run/$run"
echo "$name $run"
for ((i=0;i<240;i++)); do
  if [[ -s "$dir/ready" ]]; then
    job=$(< "$dir/ready")
    [[ "$job" =~ ^[0-9]+$ ]]
    grep -Fq "event=submit step=1_probe job=$job " "$dir/history" || {
      echo "Job $job does not match $dir/history" >&2
      exit 1
    }
    if [[ $(squeue -h -j "$job" -o '%u %j %T') != "$USER ${name}_1_probe RUNNING" ]]; then
      echo "Unexpected job owner, name or state; no signal sent to $job" >&2
      exit 1
    fi
    echo "Sending $signal to $job"
    scancel --batch --signal="$signal" "$job"
    exit 0
  fi
  if grep -q 'event=error' "$dir/history"; then cat "$dir/history"; exit 1; fi
  sleep 1
done
echo "No ready job within four minutes. Check $name/swf status; jobs may still be queued." >&2
exit 1
