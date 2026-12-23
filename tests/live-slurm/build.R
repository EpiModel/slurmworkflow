args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 1L || !nzchar(args[1]) || file.exists(args[1])) {
  stop("From the package root: Rscript tests/live-slurm/build.R <new-directory>")
}
output <- args[1]
pkgload::load_all(".")
partition <- Sys.getenv("SWF_TEST_PARTITION")
if (!nzchar(partition)) stop("Set SWF_TEST_PARTITION to your Slurm partition.")
setup <- Sys.getenv("SWF_TEST_R_SETUP")
loader <- if (nzchar(setup)) readLines(setup) else character()
stopifnot(dir.create(output))
scripts <- file.path("tests", "live-slurm", c("run.sh", "verify.sh", "failures.sh"))
stopifnot(all(file.copy(scripts, output)))

defaults <- list(
  partition = partition,
  `cpus-per-task` = 1, mem = "512M", time = "00:02:00"
)
build <- function(name, payload, options = NULL, on_failure = "stop") {
  wf <- create_workflow(name, defaults, output)
  wf <- add_workflow_step(
    wf, step_tmpl_bash_lines(payload), options,
    step_name = "probe", on_failure = on_failure
  )
  after <- step_tmpl_bash_lines(
    'echo "after $SLURM_JOB_ID" >> "$SWF_RUN_DIR/events"'
  )
  invisible(add_workflow_step(wf, after, step_name = "after"))
}

build("notice", c(
  'events="$SWF_RUN_DIR/events"',
  'trap \'echo "USR1 $SECONDS" >> "$events"; first=1\' USR1',
  'trap \'echo "USR2 $SECONDS" >> "$events"; second=1\' USR2',
  'first=0; second=0',
  'echo "$SLURM_JOB_ID" > "$SWF_RUN_DIR/ready"',
  'while (( SECONDS < 105 && (!first || !second) )); do sleep 0.3; done',
  '(( first && second )) || exit 32',
  'echo "continued" >> "$events"'
), list(signal = "B:USR1@60"))

build("cleanup", c(
  loader,
  'export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1',
  'events="$SWF_RUN_DIR/events"',
  'stop_worker() {',
  '  kill -TERM "$worker" 2>/dev/null || :',
  '  wait "$worker" || :',
  '}',
  'finish() {',
  '  trap - TERM EXIT',
  '  echo "TERM $SECONDS" >> "$events"',
  '  stop_worker',
  '  if kill -0 "$worker" 2>/dev/null; then echo alive >> "$events"; else echo gone >> "$events"; fi',
  '  echo "cleanup complete $SECONDS" >> "$events"',
  '  exit 0',
  '}',
  'setsid Rscript --vanilla -e \'writeLines(as.character(Sys.getpid()), file.path(Sys.getenv("SWF_RUN_DIR"), "worker")); Sys.sleep(45)\' &',
  'worker=$!',
  'trap stop_worker EXIT',
  'for ((i=0;i<100;i++)); do [[ -s "$SWF_RUN_DIR/worker" ]] && break; sleep 0.1; done',
  '[[ "$(cat "$SWF_RUN_DIR/worker")" == "$worker" ]] || exit 34',
  'trap finish TERM',
  'echo "ready $SECONDS" >> "$events"',
  'echo "$SLURM_JOB_ID" > "$SWF_RUN_DIR/ready"',
  'wait "$worker" || :',
  'trap - EXIT',
  'exit 35'
))

# Failure probes, run by failures.sh. Each payload acts only on its own job.
build("task-fails", c(
  'if [[ "$SLURM_ARRAY_TASK_ID" == 1 ]]; then exit 23; fi'
), list(array = "0-2"))

# `%1` keeps task 2 in the queue while task 0 cancels it.
cancel_last_task <- c(
  'if [[ "$SLURM_ARRAY_TASK_ID" == 0 ]]; then',
  '  scancel "${SLURM_ARRAY_JOB_ID}_2"',
  '  sleep 5',
  'fi',
  'echo "ran $SLURM_ARRAY_TASK_ID" >> "$SWF_RUN_DIR/events"'
)
build("task-cancelled", cancel_last_task, list(array = "0-2%1"))
build("cancelled-continue", cancel_last_task, list(array = "0-2%1"), on_failure = "continue")

# Kill the wrapper as the out-of-memory killer would. `scancel --signal=KILL`
# is an ordinary cancellation: the wrapper gets a grace period to record it.
build("wrapper-killed", c(
  'kill -KILL "$PPID"',
  'kill -KILL "$$"',
  'echo "survived" >> "$SWF_RUN_DIR/events"'
))

build("time-limit", c(
  'sleep 3600',
  'echo "survived" >> "$SWF_RUN_DIR/events"'
), list(time = "00:01:00"))
