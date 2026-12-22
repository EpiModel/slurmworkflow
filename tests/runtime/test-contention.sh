#!/bin/bash
# Exercise the three lock sites with the fake scheduler.
set -e
TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/swf-contention.XXXXXXXX")
source "$(dirname "$0")/test-engine.sh"
trap 'rm -rf "$TEST_TMP"' EXIT
rounds=${1:-20}
[[ $rounds =~ ^[1-9][0-9]*$ ]] || exit 2
mkdir --version | head -1
printf 'bash=%s filesystem=%s rounds=%s\n' \
  "$BASH_VERSION" "$(stat -f -c %T "$TEST_TMP")" "$rounds"
case_init checks
for command in sbatch squeue scancel; do
  [[ $(command -v "$command") == "$FAKE_BIN/$command" ]] || fail "missing fake $command"
done

failures=0
function report {
  printf '%s: %d/%d failed rounds\n' "$1" "$2" "$rounds"
  failures=$((failures + $2))
}

failed=0
for ((round=1; round<=rounds; round++)); do
  case_init "submit-$round"
  for i in a b; do
    "$FAKE_BIN/sbatch" --parsable "$TEMPLATE_DIR/swf.d/controller.sh" > "$CASE/$i" &
    if [[ $i == a ]]; then first=$!; else second=$!; fi
  done
  wait "$first"
  wait "$second"
  assert_no_file "$FAKE_SLURM_DIR/counter.lock"
  if [[ $(sort "$CASE/a" "$CASE/b" | paste -sd, -) != 1000,1001 ]]; then
    echo "fake sbatch round $round: $(< "$CASE/a"), $(< "$CASE/b")"
    failed=$((failed+1))
  fi
done
report 'fake sbatch pairs' "$failed"

# Leave the acquired lock in the scratch directory until both attempts finish.
function try_run_lock {
  source "$TEMPLATE_DIR/swf.d/lib.sh"
  SWF_LOCK_TIMEOUT=0 SWF_EXIT_TRAP=: swf_lock "$CASE"
}
failed=0
for ((round=1; round<=rounds; round++)); do
  case_init "run-$round"
  try_run_lock 2> "$CASE/a.err" &
  first=$!
  try_run_lock 2> "$CASE/b.err" &
  second=$!
  a=0
  b=0
  wait "$first" || a=$?
  wait "$second" || b=$?
  assert_grep 'pid=' "$CASE/lock"
  assert_grep 'host=' "$CASE/lock"
  if [[ "$a$b" != 01 && "$a$b" != 10 ]]; then
    echo "run lock round $round: statuses $a $b"
    failed=$((failed+1))
  fi
done
report 'run lock pairs' "$failed"

function probe {
  case_init "$1"
  new_workflow wf
  write_step 1 one
  "$WF/swf" start > "$CASE/a" 2> "$CASE/a.err" &
  local first=$! second a=0 b=0
  if [[ $1 == held ]]; then
    for ((i=0; i<500; i++)); do
      [[ -e "$CASE/ready" ]] && break
      sleep 0.01
    done
    assert_file "$CASE/ready"
  fi
  "$WF/swf" start > "$CASE/b" 2> "$CASE/b.err" &
  second=$!
  wait "$second" || b=$?
  if [[ $1 == held ]]; then touch "$CASE/release"; fi
  wait "$first" || a=$?
  local run
  run=$(cat "$CASE/a" "$CASE/b")
  if [[ "$a$b" != 01 && "$a$b" != 10 ]] ||
     [[ "$(< "$FAKE_SLURM_DIR/counter")" != 1000 ]] ||
     [[ -e "$WF/swf.d/run/.start.lock" ]] ||
     [[ $(find "$WF/swf.d/run" -mindepth 1 -maxdepth 1 -type d | wc -l) -ne 1 ]] ||
     ! grep -Fxq "id=$run" "$WF/swf.d/run/current.swf" ||
     ! grep -q ' event=start .*ctrl=1000' "$WF/swf.d/run/$run/history"; then
    printf '%s: start statuses %s %s\n' "$1" "$a" "$b"
    cat "$CASE"/{a,b}{,.err}
    failed=$((failed+1))
  fi
}

failed=0
for ((round=1; round<=rounds; round++)); do probe "race-$round"; done
report 'simultaneous swf starts' "$failed"

# Pause the first submission while a second start attempts to take the lock.
mkdir "$TEST_TMP/bin"
cat > "$TEST_TMP/bin/sbatch" <<'EOF'
#!/bin/bash
if (set -C; : > "$FAKE_SLURM_DIR/../ready") 2>/dev/null; then
  for ((i=0; i<500; i++)); do
    [[ -e "$FAKE_SLURM_DIR/../release" ]] && break
    sleep 0.01
  done
  [[ -e "$FAKE_SLURM_DIR/../release" ]] || exit 91
fi
exec "$REAL_FAKE_BIN/sbatch" "$@"
EOF
chmod +x "$TEST_TMP/bin/sbatch"
export REAL_FAKE_BIN="$FAKE_BIN"
ORIGINAL_PATH="$FAKE_BIN:$ORIGINAL_PATH"
FAKE_BIN="$TEST_TMP/bin"
failed=0
probe held
assert_grep 'another swf start is running' "$CASE/b.err"
rounds=1
report 'held submission' "$failed"
(( failures == 0 ))
