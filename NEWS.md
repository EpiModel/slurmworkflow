## slurmworkflow 0.1.1

- `create_workflow()` fails when `default_sbatch_opts` has no `partition`.
- `start_workflow.sh` moves the logs of earlier runs to `log/archive/`, for the
  steps that are about to run again (#32).
- Steps built with `step_tmpl_do_call()`, `step_tmpl_map()` and their `_script`
  versions print a summary of the R warnings at the end of the log.
- Extended the README and clarified the documentation of `max_array_size`.

Rebuild a workflow to get the log and warning changes.

## slurmworkflow 0.1.0

First stable release
