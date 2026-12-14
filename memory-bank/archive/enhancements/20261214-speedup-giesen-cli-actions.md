---
task_id: speedup-giesen-cli-actions
complexity_level: 2
date: 2026-12-14
status: completed
---

# TASK ARCHIVE: Speed Up CLI Actions by Cutting Redundant Subprocess Work

## SUMMARY

Eliminated redundant subprocess forks, temporary file round-trips, repeated manifest re-reads, and \(O(C \times L)\) `find` traversals across `ai-rizz`'s hot CLI paths (`list`, dual-mode `sync`/`resolve_conflicts`, git cache wrappers, and manifest parsing) using pure POSIX `sh` builtins ([PR #56](https://github.com/Texarkanine/ai-rizz/pull/56)). On WSL2, `ai-rizz list` and `ai-rizz list --all` sped up **13.9x–22.6x** (`~1.90s–1.95s` → `~84–87ms` in dual+global mode; `~630–843ms` → `~45–59ms` in global-only mode) and dual-mode `sync`/`add`/`remove` sped up **~2.0x**, while preserving upstream auto-pulling, `sync_all_modes` across active modes, and historical manifest compatibility with zero edits to existing test suites.

## REQUIREMENTS

- Single-pass manifest and ruleset symlink indexing in `cmd_list` (`build_mode_installed_index`), replacing per-item `tail | grep` pipelines and per-item `mktemp` + `find` walks.
- Pure POSIX `sh` builtin subtree rendering (`cl_print_commands_subtree`, `cl_print_skills_subtree`, `cl_print_ruleset_tree`) and zero-`expr`/`pwd` `_readlink_f` symlink resolution.
- Warm-cache git wrapper cleanup (`get_repo_dir`, `git_sync`, `sync_global_repo`) eliminating `basename`/`dirname`/`mkdir -p`/subshell `cd` overhead while keeping auto-pull on `list`, `add`, and `sync` and preserving `sync_all_modes` across active modes.
- Single-pass commit-mode deployed filename indexing (`build_commit_deploy_filename_index`) for dual-mode `resolve_conflicts` and `file_exists_in_commit_mode` covering both `.mdc` rules and `.md` commands.
- In-shell manifest header and entry parsing (`split_manifest_header`, `read_manifest_header_line`, `read_manifest_entries`, `manifest_has_entry`) preserving legacy 2-column defaults, 1-tab upgrade on remove, spaces, consecutive tabs, and 5+ column forward compatibility.
- PR #56 review rework: strengthen three test assertions in the new suites (regex-dot query check, non-exiting `return 1` marker check, and non-subshell `cmd_list` freshness check), reply to and resolve review threads, and file follow-up issues ([#57](https://github.com/Texarkanine/ai-rizz/issues/57), [#58](https://github.com/Texarkanine/ai-rizz/issues/58)) to sunset legacy compatibility layers while keeping `-s`/`--skibidi`.

## IMPLEMENTATION

- **`ai-rizz`:** Added `split_manifest_header`, `manifest_has_entry`, `print_invalid_manifest_format_error`, `read_manifest_header_line`, `build_commit_deploy_filename_index`, `build_mode_installed_index`, `cl_list_dir_sorted`, and builtin `cl_print_*` tree helpers; removed superseded `is_installed`, `check_rulesets_for_item`, `get_files_from_manifest`, and `remove_local_entries_deploying_file`; updated `git_sync` and `sync_global_repo` to create only parent directories (`${dir%/*}`) on cold clones and run `git -C "${dir}" pull` on warm caches. Three benign edge-case bugs were fixed naturally: literal manifest line matching instead of unescaped `grep` regexes, space-preserving `cmd_list` row iteration across all entity sections, and suppressing stderr `find` noise when `rulesets/` is absent.
- **New test suites:** `tests/unit/test_manifest_parsing.test.sh` (12 tests), `tests/integration/functions/test_git_sync_wrappers.test.sh` (5 tests), `tests/integration/functions/test_conflict_file_index.test.sh` (5 tests), and `tests/integration/functions/test_list_fast_index.test.sh` (5 tests).
- **Shared memory:** Added `.summem` notes recording the anti-staleness auto-pull/`sync_all_modes` contract and the cold-clone parent-only `mkdir -p` invariant. Persistent memory-bank files needed no changes.

## TESTING

- `make test-integration`: **37/37 suites passed**. `make test-unit`: **6/6 non-zsh suites passed** (all 8/8 in CI where `zsh` is installed). `shellcheck --shell=sh`: **0 new warnings** on `ai-rizz` and **0 warnings** across all 4 new test files.
- Side-by-side `/tmp` differential check comparing `09ea3f3:ai-rizz` against HEAD across a 43-item adversarial catalog (`+plus.mdc`, `-dash.mdc`, `.hid.mdc`, aliased/nested/out-of-repo symlinks, `commands/` and `skills/` magic subdirs, dual-mode `.md` commands) confirmed byte-identical manifests, deployed `.cursor/` trees, and output (save for the documented bug-fix deltas).
- Three `/niko-qa` cycles: initial QA caught blocking cold-clone destination pre-creation (`Q1`) and dead conflict helpers (`Q2`); second QA passed on the Level 2 build rework; third QA passed on the Level 1 PR #56 test-toothiness rework, confirming `/tmp` mutants (`grep` regex, `exit 1`, and cached `cmd_list` globals) fail RED on the updated tests.

## LESSONS LEARNED

Inlined from ephemeral reflection and rework cycles:

- **POSIX parameter expansions do not nest fallback operators inside `%`/`#` patterns:** `${var%/*:-/}` parses `/*:-/` as a literal glob suffix rather than falling back to `/` when `${var%/*}` is empty, returning `${var}` unchanged. Always compute `parent="${dir%/*}"` in a separate assignment first.
- **`git clone` only cleans up failed destinations it created itself:** Pre-creating `${REPO_DIR}` before `git clone` leaves an empty directory behind when cloning fails, trapping subsequent retries in `git -C "${REPO_DIR}" pull`. Only `mkdir -p` the parent directory.
- **Pass-scoped indexes avoid cache-invalidation hazards in sourced shell libraries:** Computing `BMII_ITEMS` per `cmd_list` call and clearing `_SAM_COMMIT_FILES_READY` before `sync_all_modes` returns delivers single-pass speed without stale-state bugs across sourced calls.
- **Command-substitution subshells mask side-effect and `exit` bugs in shell tests:** Calling `out=$(fn)` discards globals set by `fn` and turns `exit 1` into status `1` identically to `return 1`. Redirect `fn > file` in the current shell to test cross-call state, and emit a post-call marker to distinguish `return 1` from `exit 1`.

## PROCESS IMPROVEMENTS

Differential `/tmp` sandbox harnesses comparing `git show <base>:ai-rizz` against working-tree `./ai-rizz` proved high-leverage for performance refactors, catching subtle ordering and stderr behaviors across combinatoric catalog shapes alongside unit/integration TDD.

## TECHNICAL IMPROVEMENTS

If further entity types or sync surfaces are added later, a single invalidated per-invocation deploy-plan table (`mode<TAB>entry<TAB>kind<TAB>deployed_basename<TAB>resolved_target`) could unify `cmd_list` glyph precedence, `resolve_conflicts`, `file_exists_in_commit_mode`, and `copy_entry_to_target`. Legacy compat cleanups are tracked separately in [#57](https://github.com/Texarkanine/ai-rizz/issues/57) and [#58](https://github.com/Texarkanine/ai-rizz/issues/58).

## NEXT STEPS

Mark [PR #56](https://github.com/Texarkanine/ai-rizz/pull/56) ready for review and merge once CI completes on the archive commit. Follow-up issues [#57](https://github.com/Texarkanine/ai-rizz/issues/57) and [#58](https://github.com/Texarkanine/ai-rizz/issues/58) are open for future cleanup.
