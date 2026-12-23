# Signals and failures on real Slurm

These are manual release tests. `build.R` creates portable workflow
directories and copies the scripts beside them. Only `run.sh` and
`failures.sh start` submit jobs. The tests are excluded from the R source package.

## Build locally

From the `slurmworkflow` checkout, with `pkgload` installed, replace
`compute` with your Slurm partition and `cluster` with your login host:

```bash
SWF_TEST_PARTITION=compute Rscript --vanilla tests/live-slurm/build.R ../signal-check
scp -r ../signal-check cluster:projects/
```

Use a fresh directory locally and on the cluster. Configure the following
variables **before building**:

- `SWF_TEST_PARTITION` (required): a partition or comma-separated list.
- `SWF_TEST_R_SETUP` (optional): local file containing shell commands that
  make `Rscript` available on a worker, for example `module load R`.
  Leave unset when `Rscript` is already available in batch jobs.

The cleanup test needs `setsid` and `Rscript` on the compute node.
All tests need a shared workflow directory.
Each signal payload requests one processor, 512 megabytes and two minutes. A
successful test pair uses three payload jobs and five short controller jobs.

## Signal tests: run on the login node

```bash
cd ~/projects/signal-check
bash run.sh notice
bash run.sh cleanup
set -o pipefail
bash verify.sh | tee results.txt
```

Each runner waits for its probe to report readiness. It checks the job
number against the new run's history and checks the owner, name and state
in `squeue` before sending `scancel --batch --signal=...`. Only the batch
shell is targeted, so delivery to the payload exercises the wrapper.

- **`notice PASS`**: the runner sends `USR2`; Slurm sends `USR1` through
  `--signal=B:USR1@60`. Both traps run, the payload continues, step two
  runs and the controller records `event=end`. Warning timing varies.
- **`cleanup PASS`**: the runner sends `TERM` after an R worker starts in
  a separate session. The trap sends `TERM` only to the worker it started,
  waits for it and exits zero. The wrapper must still record 143.
  The controller reports `step_failed:1_probe` and never submits step two.
  A failed controller job is expected for this test.

If a probe takes over four minutes to start, `run.sh` exits without
signalling it. Check `notice/swf status` or `cleanup/swf status`; use the
corresponding `swf stop` before retrying if still active. The verifier waits
up to 150 seconds per workflow and can be rerun after queue delays. To check
saved runs without submitting jobs, keep both workflow directories including
`swf.d/run` and `log`, and run `bash tests/live-slurm/verify.sh /path/to/copy`
from the checkout. It checks the latest run of each workflow.

## Failure tests

Each payload fails, cancels or kills its own job, so nothing has to be sent
from the login node:

```bash
bash failures.sh start
bash failures.sh verify   # once the runs are over
```

Add workflow names to run or check only some of them. `verify` does not wait:
it prints `UNFINISHED` for a run in progress and can be repeated.

| Workflow | What happens | Expected |
|---|---|---|
| `task-fails` | array task 1 of 0-2 exits with 23 | stops, `failed=1` |
| `task-cancelled` | task 2 is cancelled before it starts | stops, `missing=1` |
| `cancelled-continue` | same, with `on_failure = "continue"` | next step runs, task 2 listed as missing |
| `wrapper-killed` | the wrapper gets `SIGKILL`, as when out of memory | stops, `missing=1` |
| `time-limit` | the payload outlasts its 1 minute limit | stops, marker 143 |

`time-limit` ends after the cluster's `OverTimeLimit`, which can add several
minutes. `start` also checks that `swf status` shows the first controller.
Do not use `scancel --signal=KILL` to imitate a killed wrapper: Slurm treats
it as an ordinary cancellation, and the wrapper has time to record 143.

## Reference runs

On 2026-12-23 the five failure tests passed at `bf482dc` on Slurm 22.05.10,
with an `OverTimeLimit` of 10 minutes.

On 2026-12-22 both signal probes from `59e81e8` passed on Slurm 22.05.10 with R 4.6.1.
The notification payload received `USR2` at 1 second and `USR1` at 30
seconds. The termination payload recorded `gone` and `cleanup complete`
at 5 seconds. The verifier checks the events regardless of their timing.
