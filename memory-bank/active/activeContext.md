# Active Context

## Current Task: speedup-giesen-cli-actions
**Phase:** PLAN - COMPLETE (re-plan addressing Preflight findings)

## What Was Done
- Updated `memory-bank/active/tasks.md` to resolve both Preflight `FAIL (fixable)` findings and fold in Advisories A1–A6 plus side-by-side differential verification:
  - **Fixable 1 (Unit 3)**: Renamed index to `build_commit_deploy_filename_index()` / `_SAM_COMMIT_FILES`, preserving single-file basenames of *any* extension (including `.md` commands) plus recursive `*.mdc` under directory entries, and added a dual-mode `.md` command commit-wins test.
  - **Fixable 2 (Test tiers)**: Moved `test_git_sync_wrappers.test.sh`, `test_conflict_file_index.test.sh`, and `test_list_fast_index.test.sh` to `tests/integration/functions/`; kept `test_manifest_parsing.test.sh` in `tests/unit/`.
  - **Advisories A1–A6**: Preserved symlink basename equality (`${slink##*/}` = `${rel##*/}`) and `cl_repo_dir` anchoring in `build_mode_installed_index()`; matched `find` non-symlink file/dir and dotfile predicates; replaced `|| var=""` with `var=""; read -r var < f || [ -n "${var}" ] || true` (tested on unterminated header-only manifests); refined restricted-`PATH` save/restore and dropped builtin `pwd` from red expectations; cleaned Unit 2 step 2 prose; recorded the 2 intentional bug-fix deltas (literal entry match vs unescaped regex `.`, and space-safe `cmd_list` iteration); and added a `/tmp` side-by-side differential + timing comparison against `09ea3f3:ai-rizz` in Unit 4.

## Next Step
- Update `memory-bank/active/progress.md`, commit `chore: saving work before preflight phase`, and re-run `/niko-preflight` via subagent.
