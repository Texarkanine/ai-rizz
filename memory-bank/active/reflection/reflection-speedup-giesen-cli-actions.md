---
task_id: speedup-giesen-cli-actions
date: 2026-12-13
complexity_level: 2
---

# Reflection: Speed Up CLI Actions by Cutting Redundant Subprocess Work

## Summary

Eliminated redundant subprocess forks, temporary file round-trips, repeated manifest re-reads, and \(O(C \times L)\) `find` traversals across `ai-rizz`'s hot CLI paths using pure POSIX `sh` builtins. `ai-rizz list` and `ai-rizz list --all` sped up **13.9x–22.6x** (`~1.90s–1.95s` → `~84–87ms` in dual+global mode; `~630–843ms` → `~45–59ms` in global-only mode) and dual-mode `sync`/`add`/`remove` sped up **~2.0x** while keeping all 37 integration suites and all non-zsh unit suites green with zero edits to existing tests.

## Requirements vs Outcome

Every operator-approved scope item was delivered: single-pass manifest/ruleset install indexing in `cmd_list` (Finding 1), builtin subtree rendering and zero-`expr`/`pwd` `_readlink_f` resolution (Finding 2), warm-cache git wrapper cleanup while retaining upstream auto-pulling on `list`/`add`/`sync` (Finding 3, reduced scope), full preservation of `sync_all_modes` across active modes (Finding 4, struck by operator), single-pass commit deploy filename indexing in dual-mode conflict resolution (Finding 5), and in-shell manifest header/entry parsing preserving legacy 2-column defaults, 1-tab upgrade on remove, 4-column spaces/consecutive tabs, and 5+ column forward compatibility (Finding 6).

## Plan Accuracy

The 4-unit sequence and file boundaries held cleanly through implementation. Preflight surfaced two key details before Build started: `get_files_from_manifest` covered `.md` commands (via single-file basenames) in addition to `.mdc` rules despite having no dual-mode command conflict test, and GNU `find "$@"` with zero positional arguments implicitly walks `.` (`$PWD`) unless guarded by `[ $# -gt 0 ]`.

## Build & QA Observations

Strict TDD across all four units and a `/tmp` differential check against `09ea3f3:ai-rizz` made the core `cmd_list`, manifest-parsing, and conflict-index rewrites land smoothly. The first QA run caught a genuine blocking bug (Q1): `mkdir -p "${REPO_DIR%/*:-/}"` in `git_sync` (and `sync_global_repo`) created `${REPO_DIR}` itself because `%` treated `/*:-/` as an unmatched suffix pattern, preventing `git clone` from cleaning up the target directory on a failed initial clone and trapping later `init` retries in `git -C ... pull`. QA also flagged dead conflict helpers (Q2) and duplicated header-error messages (Q3). Fixing Q1–Q3, Q5, and Q6 in a short TDD rework pass produced a clean QA pass on re-run.

## Insights

### Technical
- **POSIX parameter expansions do not nest fallback operators inside `%`/`#` patterns**: `${var%/*:-/}` parses `/*:-/` as a literal glob suffix rather than falling back to `/` when `${var%/*}` is empty, returning `${var}` unchanged. Always split multi-step parameter expansions across separate assignments (`parent="${dir%/*}"`).
- **`git clone` only cleans up failed destinations it created itself**: Pre-creating the clone destination directory before `git clone` leaves an empty directory behind when cloning fails; any `[ -d "${REPO_DIR}" ]` warm-cache check then misroutes retries into `git -C "${REPO_DIR}" pull` (which fails or walks upward into a parent git repository).
- **Pass-scoped indexes avoid cache-invalidation hazards in sourced shell libraries**: Because integration suites source `ai-rizz` once and mutate manifests between direct `cmd_*` / `sync_all_modes` calls, computing `BMII_ITEMS` per `cmd_list` invocation and clearing `_SAM_COMMIT_FILES_READY` before `sync_all_modes` returns gave single-pass speed with zero stale-cache bugs.

### Process
- **Differential sandbox testing complements black-box TDD on performance refactors**: Running `git show <baseline>:ai-rizz` vs working-tree `./ai-rizz` in `/tmp` on adversarial catalog shapes (`+plus.mdc`, `-dash.mdc`, `.hid.mdc`, aliased symlinks, out-of-repo symlinks, dual-mode `.md` commands) verified byte-for-byte parity on combinations no unit test covered individually.

### Million-Dollar Question

If sub-100ms WSL2 latency and multi-entity parity (`.mdc` rules, `.md` commands, `SKILL.md` skills, and rulesets) had been foundational assumptions from the start, `ai-rizz` would build a single per-invocation **deploy-plan table** right after `git_sync`/`sync_global_repo` (`mode<TAB>entry<TAB>kind<TAB>deployed_basename<TAB>resolved_target`), invalidated automatically by `add_manifest_entry_to_file` and `remove_manifest_entry_from_file`. `cmd_list` glyph precedence, `resolve_conflicts`, `file_exists_in_commit_mode`, and `copy_entry_to_target` would all query that single table instead of maintaining separate manifest and ruleset traversal rules.
