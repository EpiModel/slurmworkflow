args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 1L || !nzchar(args[1]) || file.exists(args[1])) {
  stop("From the package root: Rscript tests/live-slurm/build.R <new-directory>")
}
output <- args[1]
pkgload::load_all(".")
helper <- file.path(Sys.getenv("EPIMODELHPC_DIR", "../EpiModelHPC"), "R", "hpc_doctor.R")
source(helper)
stopifnot(dir.create(output))
scripts <- file.path("tests", "live-slurm", c("run.sh", "verify.sh"))
stopifnot(all(file.copy(scripts, output)))

defaults <- list(
  partition = Sys.getenv("SWF_TEST_PARTITION", "epimodel,short-cpu"),
  `cpus-per-task` = 1, mem = "512M", time = "00:02:00"
)
build <- function(name, payload, options = NULL) {
  wf <- create_workflow(name, defaults, output)
  wf <- add_workflow_step(wf, step_tmpl_bash_lines(payload), options, step_name = "probe")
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

setup <- Sys.getenv("SWF_TEST_R_SETUP")
loader <- if (nzchar(setup)) readLines(setup) else c(
  '. /projects/epimodel/spack/share/spack/setup-env.sh',
  'spack load r@4.6.1'
)
build("cleanup", c(
  loader,
  'export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1',
  swf_cleanup_r_workers(),
  'events="$SWF_RUN_DIR/events"',
  'finish() {',
  '  trap - TERM EXIT',
  '  echo "TERM $SECONDS" >> "$events"',
  '  cleanup_r_workers',
  '  wait "$worker" || :',
  '  if kill -0 "$worker" 2>/dev/null; then echo alive >> "$events"; else echo gone >> "$events"; fi',
  '  echo "cleanup complete $SECONDS" >> "$events"',
  '  exit 0',
  '}',
  'setsid Rscript --vanilla -e \'writeLines(as.character(Sys.getpid()), file.path(Sys.getenv("SWF_RUN_DIR"), "worker")); Sys.sleep(45)\' &',
  'worker=$!',
  'for ((i=0;i<100;i++)); do [[ -s "$SWF_RUN_DIR/worker" ]] && break; sleep 0.1; done',
  '[[ "$(cat "$SWF_RUN_DIR/worker")" == "$worker" ]] || exit 34',
  'trap finish TERM',
  'echo "ready $SECONDS" >> "$events"',
  'echo "$SLURM_JOB_ID" > "$SWF_RUN_DIR/ready"',
  'wait "$worker" || :',
  'exit 35'
))
