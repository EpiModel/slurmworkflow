# The wrapper contract

What any wrapper around slurmworkflow (the R package, or one in another
language) must uphold. The bash engine (`swf`, `swf.d/*.sh`) is the only
thing that runs between steps. It trusts the files a wrapper writes and
validates the layout and the options, but trusts the rest. Everything below
is the wrapper's job unless it is marked **engine checks**.

A wrapper has up to three roles:

1. **Builder**: writes a workflow directory (once, on the user's computer).
2. **Steerer**: changes the course of a running workflow (from a job, or the
   login node).
3. **Payload runtime**: the code a step runs (R templates, Python scripts...).

## 1. Files: the `.swf` grammar

- UTF-8, LF. Line 1 is exactly `#!swf-v1`. `#` starts a comment line; empty
  lines are ignored.
- Every other line is `key=value`. The key is `[A-Za-z0-9_.-]+`, up to the
  first `=`. The value is the rest of the line, verbatim: no quoting, no
  escaping, no trimming. **A trailing space is part of the value.**
- No newline, CR or NUL inside a value. Keys are unique within a file.
- Numbers are written as plain integers or decimals: `180`, never `180.0`,
  `1e+05` or `TRUE`. Booleans are `1` (or the key is absent).
- Write to a temporary file in the same directory, then rename. Never write
  in place: concurrent readers see half-written files (measured: 37 of 120
  reads failed).
- Never `source` or `eval` a `.swf` file.

**Engine checks:** the header, key syntax, duplicates and `=`, at read time.
The error stops the controller (`invalid_submission`) or `swf`.

## 2. Builder

### Layout

```
<root>/                     name = basename, [A-Za-z][A-Za-z0-9._-]*, <= 64 chars
├── swf                     copied from the engine template, executable
└── swf.d/
    ├── lib.sh controller.sh job.sh       copied unmodified
    ├── workflow.swf
    ├── sbatch_rules.swf
    └── steps/<N>_<name>/{step.swf, instructions.sh, ...}
```

- Copy the engine files **unmodified**, from the same slurmworkflow version
  as the rules you write. `swf` must be executable.
- Steps are numbered `1..N` **contiguously**, unpadded. `N` is the build
  order and defines the default successor. Names match
  `^[A-Za-z][A-Za-z0-9_-]*$`, at most 64 characters, unique, never all
  digits. The directory name is the only place a name is stored.
- **Engine checks** (`swf check`, run by `swf start`, which refuses to start
  and lists every problem): every entry of `steps/` is `<N>_<name>` with a
  valid name; numbers are exactly `1..N`; names are unique; each step has
  `step.swf` and `instructions.sh`; every `.swf` parses; every non-empty
  static `next` names an existing step; `on_failure` values are valid;
  `workflow.swf` and `sbatch_rules.swf` exist; every `opt.*` passes the option
  rules below.
- `job.sh` launches `instructions.sh` in a child using the job's Bash
  executable with `-e`, inherited standard input and exported variables
  (including `BASH_ENV` if set). The child starts in the submission working
  directory. Use `exit`, never a top-level `return`. Any extra files a
  template needs live in the step directory.

### `workflow.swf`

- `opt.<option>`: the workflow defaults, for the builder. The engine never
  reads or applies them at run time; the builder merges them into every step
  when it writes it.
- `ctrl.opt.<option>`: options of the controller jobs (typically
  `partition`, `account`). Read by every controller. A controller that stops
  the workflow on a failed step exits non-zero: give it `mail-user` and
  `mail-type=FAIL` (the R builder does when the defaults have `mail-user`) so
  the user is told.

### `sbatch_rules.swf`

`valid`, `reserved` and `exclusive.<group>` lists (space-separated option
names). `swf override` uses them to validate and merge. Write the rules of the
slurmworkflow version whose engine you copied. `reserved` must contain
`dependency job-name output parsable export export-file`.

**Engine checks:** `swf check`, `swf override` before writing, and every
controller before submitting validate each `opt.*` key of the submission: the name is in `valid`,
not in `reserved`, and not empty, and the value is not empty. They also
check `skip` and `repeat` (`1` or `0`) and `on_failure`. A controller that
finds an invalid option records `event=error reason=invalid_option:<key>` and
exits 1.

### `step.swf`: a resolved submission

- `opt.<option>=<value>`: **every** sbatch option of the step, already
  merged with the workflow defaults, with exclusive groups resolved (only one
  of `mem`, `mem-per-cpu`, `mem-per-gpu`), long names without `--`, no
  reserved option. The controller passes each line as one argument,
  `--<option>=<value>`, and adds nothing but `--job-name`, `--output`,
  `--parsable` and, for controllers, `--dependency`.
- `next`: three states, all meaningful:
  - absent: run step N+1 next (or end if there is none);
  - `next=<name>`: run that step next (a **name**, never a number);
  - `next=` (empty): end the workflow after this step.
- `on_failure`: `stop` (the default when absent) or `continue`. See
  "Failures" below. Any other value is an error.
- `data.<key>`: template data, opaque to the engine. Payloads read it
  through `$SWF_SUBMISSION`.
- Never `skip`, `repeat` or `origin.*`: those belong to runtime messages.
  (`skip=1` in a `step.swf` makes the step never run.)

## 3. Steerer

- **Use the `swf` command** (`"$SWF_CMD" next|override ...`, or
  `<root>/swf` from the login node). It resolves names (and numbers, with a
  note on stderr: prefer names), merges with the target's submission, applies the rules,
  validates, locks and writes atomically. Writing under `swf.d/run/` by hand
  is unsupported.
- **Locks** are regular files created exclusively with Bash `noclobber`.
  `swf.d/run/.start.lock` rejects concurrent starts immediately.
  `swf.d/run/<id>/lock` serializes messages and controller decisions;
  contenders wait up to 60 seconds by default. Each file records the
  process number and host. Remove a stale file only after confirming the
  owner is gone and the workflow is idle.
- Arguments go to `swf` as separate argv elements. Use the language's argv
  API (`system2(cmd, shQuote(args))` in R, `subprocess.run([...])` in
  Python), never a joined string.
- A non-zero exit from `swf` **must** become an error in the wrapper,
  carrying `swf`'s stderr. Never ignore it, never retry blindly.
- Semantics the wrapper must not hide:
  - **One-shot**: an override applies to the next submission of that step
    only; the next one reverts to `step.swf`.
  - **Aggregation**: several overrides of the same step before it is
    submitted merge (last value per key wins). `--reset` starts from
    `step.swf`. `skip` is not inherited: a later override without `--skip`
    submits the step.
  - **`next` is last-writer-wins** across all writers of the run. Replacing a
    pending `next` with a different value writes `event=replace` to the
    history and a warning on stderr.
  - `repeat=1` (map continuation) runs the same step again before any
    pending `next`. A later override of that step keeps `repeat=1` and the
    continuation's slice (`data.map.*`, `opt.array`) unless `--reset` is
    given. Slices of one wave therefore inherit the wave's override.
  - `swf override --on-failure stop|continue` changes what a failure of that
    one submission does.
  - `skip=1` (or a map size of 0) does not submit; the step's `next` (or
    N+1) follows.
  - Messages go to the run in `$SWF_RUN_ID`, else the current run. A stopped
    run, an ended run (last event `end` or `error`), or a run directory that
    does not exist, refuses them (`swf` exits non-zero).
- `next` and `override` are **dangerous**: they can loop forever or skip
  work. Document them as such and prefer a static `next` at build time.

## 4. Payload runtime

- **Environment.** With `--export=NONE`, Slurm still supplies `SLURM_*`
  variables and may load the user's login environment. Load modules and
  set paths in the step's `setup_lines`. The engine sets:
  `SWF_ROOT`, `SWF_NAME`, `SWF_RUN_ID`, `SWF_RUN_DIR`, `SWF_LOG_DIR`,
  `SWF_CMD`, `SWF_CUR` (number), `SWF_CUR_NAME`, `SWF__CUR_DIR`,
  `SWF__INSTRUCTIONS_SCRIPT`, `SWF_SUBMISSION`.
- **`$SWF_SUBMISSION` is the source of truth** for what this job was
  submitted with (the step's `step.swf` or a claimed override). Never read
  `step.swf` to learn the current array size, offset or options.
- **Notifications.** `job.sh` forwards USR1 and USR2 to the running payload
  only and resumes waiting for its exit status. The payload must trap any
  warning it wants to survive. No notifications are queued before launch.
- **Failures.** A non-zero payload exit or a failed pre-flight check writes
  a `failed/` marker when the run directory is writable. On TERM, INT or HUP
  the wrapper signals its process group if it leads it, otherwise the child
  alone (INT becomes TERM). It records 128 plus the original signal number
  before waiting for cleanup. Slurm controls the grace period.
- **Completion.** A wrapper clears its previous result on restart and creates
  an empty `success/<job>` or `success/<array>_<task>` after a zero payload
  exit. This confirms payload completion only. A requeue cancelled before
  the wrapper restarts can leave a previous result visible.
- **Failures stop the workflow** unless the submission has
  `on_failure=continue`. The next controller, before claiming any message,
  checks the finished submission's `opt.array` indices (or the single job)
  after `afterany`. It retries unresolved paths five times at 0.2 second
  intervals and records remaining gaps in `missing/`. Any failure marker
  takes precedence over success. For failures or gaps the controller records
  `event=error reason=step_failed:<N>_<name> failed=<count>` with
  `missing=<count>` when results are missing, submits
  nothing, leaves the pending messages in place, and exits 1. With
  `on_failure=continue` the failure is only recorded (`swf status` lists it)
  and the run goes on.
- **Arrays**: the engine never numbers items; it only passes
  `SLURM_ARRAY_TASK_ID` (0-based within this submission) and the `data.*`
  keys. The map convention is language-neutral and 0-based:
  `pos = data.map.offset + SLURM_ARRAY_TASK_ID`, valid when
  `0 <= pos < data.map.total`. `data.map.offset` is the number of items
  already handled by earlier slices, not an index. Each runtime converts
  `pos` to its own convention at the last moment: R uses `pos + 1`; Python
  and bash use `pos`. A slice covers `expected = min(data.map.max_array_size,
  data.map.total - data.map.offset)` items: the array must be exactly
  `0-(expected - 1)` (plus an optional `%k` throttle). The R runtime checks
  the `data.map.*` keys (present, integers, `0 <= offset < total`,
  `max_array_size >= 1`) and `SLURM_ARRAY_TASK_COUNT`, `_MIN` and `_MAX`
  against the expected slice, and fails every task otherwise. Other runtimes
  should do the same: an override of `array` that does not match the map data
  otherwise drops or mis-maps items silently.
  Wrappers implementing their own maps use the same keys (`map.n_items`,
  `map.max_array_size`, `map.offset`, `map.total`, all non-negative
  integers) so that `set_map_size()` and `swf override` work the same way
  for every language.
- **Step numbers are positions, not identities.** Refer to steps by name;
  never compute targets with `SWF_CUR ± k`.
- **Run-scoped state** (counters, flags, intermediate files that must not
  survive a restart) goes in `$SWF_RUN_DIR`. A restart is a new run: one
  started again with `swf start -s <step>` begins with an empty
  `$SWF_RUN_DIR`.
- Do not depend on job names or log paths unless you treat them as the
  documented formats: `<wf>_<N>_<name>`, `<wf>_ctrl`,
  `log/<run_id>/<N>_<name>_<job>_<task>.out`.

## 5. What the engine guarantees

- Steps run one at a time. The next controller starts only after **every**
  task of the previous submission has ended (`afterany` on the job ID). It
  receives that job ID and stops the run if the job left a failure marker
  (unless `on_failure=continue`).
- Each `opt.*` value reaches `sbatch` as exactly one argument (spaces,
  quotes, `*`, `$` included).
- Every decision is recorded in `swf.d/run/<id>/history`: start, submit,
  claim, skip, replace, end, stop, error. Errors carry a reason with detail
  (`step_failed:<N>_<name>`, `step_not_found:<value>`,
  `invalid_option:<key>`, `sbatch_failed:<N>_<name>`, `lock_timeout`). `swf status` and `swf log` read it.
- `swf stop` marks the run stopped and cancels its jobs. If a cancellation
  fails, it exits non-zero and `swf start` refuses until another `swf stop`
  succeeds. A controller of a stopped or replaced run exits without submitting,
  or cancels the jobs it was submitting.
- Nothing needs R, Python or `sacct` on the cluster: bash 4.2, coreutils,
  `sbatch`, `squeue`, `scancel`.
