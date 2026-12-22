# Signal handling on real Slurm

These are manual release tests. `build.R` creates two portable workflow
directories and copies the runner and verifier beside them. Only `run.sh`
submits jobs. The tests are excluded from the R source package.

## Build locally

From the `slurmworkflow` checkout, with `pkgload` installed and
[EpiModelHPC](https://github.com/EpiModel/EpiModelHPC) checked out next to it:

```bash
Rscript --vanilla tests/live-slurm/build.R ../signal-check
scp -r ../signal-check rsph:projects/
```

Use a fresh directory locally and on the cluster. `rsph` is the login host
alias. The default partitions are `epimodel,short-cpu`. The cleanup payload
loads R 4.6.1 through the Emory Spack installation. For another site, set
these variables **before building**:

- `EPIMODELHPC_DIR`: checkout containing `R/hpc_doctor.R`.
- `SWF_TEST_PARTITION`: a partition or comma-separated list.
- `SWF_TEST_R_SETUP`: local file containing the shell commands that make
  `Rscript` available on a worker. Use an empty file if already available.

The generated workflow embeds `swf_cleanup_r_workers()` from that checkout.
It needs Linux `/proc`, `pgrep`, `setsid` and a shared workflow directory.
Each payload requests one processor, 512 megabytes and two minutes. A
successful test pair uses three payload jobs and five short controller jobs.

## Run on the login node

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
  a separate session. The trap calls the EpiModelHPC cleanup function,
  waits for the worker and exits zero. The wrapper must still record 143.
  The controller reports `step_failed:1_probe` and never submits step two.
  A failed controller job is expected for this test.

If a probe takes over four minutes to start, `run.sh` exits without
signalling it. Check `notice/swf status` or `cleanup/swf status`; use the
corresponding `swf stop` before retrying if still active. The verifier waits
up to 150 seconds per workflow and can be rerun after queue delays. To check
saved runs without submitting jobs, keep both workflow directories including
`swf.d/run` and `log`, and run `bash tests/live-slurm/verify.sh /path/to/copy`
from the checkout. It checks the latest run of each workflow.

## Reference run

On 2026-12-22 both tests passed on Slurm 22.05.10 with
[slurmworkflow `2bb31c1`](https://github.com/EpiModel/slurmworkflow/commit/2bb31c166ec61dabe6bfa1ea1ac71b7c4e5ba4fb)
and [EpiModelHPC `a06bf1f`](https://github.com/EpiModel/EpiModelHPC/commit/a06bf1ffe49a5a626192c7f9a06906462823afe7).
The notification payload received `USR2` at 0 seconds and `USR1` at 31
seconds. The termination payload recorded `gone` and `cleanup complete`
at 2 seconds. These timings are observations, not pass criteria.
