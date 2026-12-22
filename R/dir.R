# Helpers to create files and directories for workflows.

#' @keywords internal
#' @noRd
get_templates_dir <- function() system.file("templates", package = "slurmworkflow", mustWork = TRUE)

#' @keywords internal
#' @noRd
create_build_dir <- function(path, recursive = FALSE) {
  if (!dir.create(path, recursive = recursive, showWarnings = FALSE)) {
    if (file.exists(path)) {
      stop("The path \"", path, "\" already exists.", call. = FALSE)
    }
    stop("Could not create directory \"", path, "\".", call. = FALSE)
  }
  # A user template can change the working directory before it fails.
  normalizePath(path, mustWork = TRUE)
}

#' @keywords internal
#' @noRd
copy_workflow_template <- function(wf_root) {
  wf_tmpl_dir <- file.path(get_templates_dir(), "workflow")
  tmpl_files <- list.files(
    wf_tmpl_dir, all.files = TRUE, full.names = TRUE, no.. = TRUE
  )
  copied <- file.copy(tmpl_files, wf_root, recursive = TRUE)
  required <- c("swf", file.path("swf.d", c("lib.sh", "controller.sh", "job.sh")))
  if (!all(copied) || !all(file.exists(file.path(wf_root, required)))) {
    stop("Failed to copy the workflow template to \"", wf_root, "\".",
         call. = FALSE)
  }
  if (.Platform$OS.type != "windows" &&
      !Sys.chmod(file.path(wf_root, "swf"), mode = "0755")) {
    stop("Could not make swf executable in ", wf_root, ".", call. = FALSE)
  }
  create_build_dir(file.path(wf_root, "swf.d", "steps"))
}

#' Copy an R script to `<step_dir>/script.R` and return the new path.
#' @keywords internal
#' @noRd
copy_step_script <- function(r_script, step_dir) {
  dest <- file.path(step_dir, "script.R")
  if (!file.copy(r_script, dest, overwrite = TRUE)) {
    stop("Failed to copy \"", r_script, "\" to \"", dest, "\".", call. = FALSE)
  }
  dest
}
