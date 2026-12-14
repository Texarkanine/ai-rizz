# Task: Speed Up CLI Actions by Cutting Redundant Subprocess Work

* Task ID: speedup-giesen-cli-actions
* Complexity: Level 2
* Type: simple enhancement

Eliminate redundant subprocess forks, temporary file round-trips, repeated manifest re-reads, and \(O(C \times L)\) `find` traversals across `ai-rizz`'s hot CLI paths (`list`, dual-mode `sync`/`resolve_conflicts`, git cache wrappers, and startup/`remove` manifest parsing) using pure POSIX `sh` builtins while keeping observable CLI behavior, auto-pull freshness on `list`/`add`/`sync`, `sync_all_modes` across active modes, symlink sandboxing, and legacy 2-column/4-column manifest compatibility intact.

## Test Plan (TDD)

### Behaviors to Verify

- Legacy 2-column header parsing: calling `split_manifest_header` on `repo<TAB>target` → sets `SMH_SOURCE_REPO="repo"`, `SMH_TARGET_DIR="target"`, `SMH_RULES_PATH="rules"`, `SMH_RULESETS_PATH="rulesets"`, and `SMH_IS_LEGACY_2COL="true"`.
- Standard 4-column header parsing with spaces: calling `split_manifest_header` on `repo<TAB>my target/dir<TAB>my docs<TAB>my sets` → preserves internal spaces in every field and sets `SMH_IS_LEGACY_2COL="false"`.
- Consecutive tab preservation without `IFS` whitespace collapse: calling `split_manifest_header` on `repo<TAB>target<TAB><TAB>custom_sets` → sets `SMH_RULES_PATH=""` and `SMH_RULESETS_PATH="custom_sets"` rather than shifting `custom_sets` into `SMH_RULES_PATH`.
- Forward-compatible 5+ column header parsing: calling `split_manifest_header` on `repo<TAB>target<TAB>docs<TAB>sets<TAB>future_field` → sets `SMH_RULESETS_PATH="sets"` and ignores trailing columns beyond column 4.
- Tabless or empty manifest header rejection: calling `read_manifest_metadata` on a 0-byte file or a first line with no tab character → exits non-zero with `Invalid manifest format`.
- Exact literal entry lookup without regex wildcard matching: calling `manifest_has_entry` for `rules/fooXmdc` against a manifest containing `rules/foo.mdc` → returns `1`, while `rules/foo.mdc` returns `0`, header line 1 is never matched as an entry, blank lines are ignored, and a final entry lacking a trailing newline still matches.
- Fresh manifest re-parse across calls in one shell: modifying `ai-rizz.local.skbd` header on disk and re-running `cache_manifest_metadata` → immediately updates `SOURCE_REPO`, `TARGET_DIR`, `RULES_PATH`, and `RULESETS_PATH` without stale values.
- Legacy 2-column header auto-upgrade on entry removal: calling `remove_manifest_entry_from_file` on a 1-tab legacy manifest → removes the target entry and rewrites line 1 to the 4-column format with default `rules` and `rulesets` paths.
- Upstream auto-pull preserved on `list`: committing a new rule to the upstream `file://` repository after `cmd_init` and running `cmd_list --all` with unstubbed `git_sync` → pulls the new commit and lists the newly added rule; `sync_global_repo` similarly clones when missing and pulls upstream commits when present; `get_repo_dir` resolves identical cache paths inside nested git subdirectories and outside git in directories with spaces.
- Commit-mode `.mdc` index accuracy and non-staleness across `sync_all_modes` runs: running `sync_all_modes` in dual mode suppresses a conflicting local ruleset file in favor of commit mode, and after removing that rule from `COMMIT_MANIFEST_FILE` and calling `sync_all_modes` again in the same shell → redeploys the local ruleset's copy to `.cursor/rules/local/` without stale suppression; calling `file_exists_in_commit_mode` directly outside `sync_all_modes` reflects edits to `COMMIT_MANIFEST_FILE` immediately.
- Single-pass `cmd_list` mode index and symlink coverage: calling `build_mode_installed_index` and `cmd_list` with direct manifest entries, symlinked `.mdc` rules in ruleset roots and subdirectories, symlinked embedded skills under `rulesets/<r>/skills/`, and out-of-repo symlinks → marks in-repo symlink targets as installed with `commit > local > global > uninstalled` precedence, skips out-of-repo symlinks, preserves spaces in names, and reflects manifest edits on a subsequent `cmd_list` call in the same shell without stale index state.

### Test Infrastructure

- Framework: `shunit2` (`./shunit2` at repository root) with shared setup helpers in `tests/common.sh`
- Test location: `tests/unit/` (`make test-unit`) and `tests/integration/` (`make test-integration`)
- Conventions: POSIX `#!/bin/sh` scripts named `test_<feature>.test.sh` with `test_<behavior>()` functions, isolated `mktemp -d` `HOME` and working directories in `setUp`/`tearDown`, explicit `return 0` at end of tests whose final check is negated, and `--no-gpg-sign` on all git commits
- New test files:
  - `tests/unit/test_manifest_parsing.test.sh`
  - `tests/unit/test_git_sync_wrappers.test.sh`
  - `tests/unit/test_conflict_file_index.test.sh`
  - `tests/unit/test_list_fast_index.test.sh`

## Implementation Plan

### 1. In-Shell Manifest Parsing and Entry Lookup — executable

- Files: `ai-rizz`, `tests/unit/test_manifest_parsing.test.sh`

1. Stub tests: Create `tests/unit/test_manifest_parsing.test.sh` sourcing `tests/common.sh` and `ai-rizz` with empty `test_*` functions covering `split_manifest_header` (2-column legacy, 4-column with spaces, consecutive tabs, 5-column forward compatibility), `manifest_has_entry` (exact match, dot non-wildcard, header exclusion, blank lines, missing trailing newline), fresh `cache_manifest_metadata` re-parse after file edit, and 1-tab upgrade in `remove_manifest_entry_from_file`.
2. Stub interface: Add documented POSIX stubs in `ai-rizz` for `split_manifest_header()` (`smh_` prefix, setting `SMH_SOURCE_REPO`, `SMH_TARGET_DIR`, `SMH_RULES_PATH`, `SMH_RULESETS_PATH`, `SMH_IS_LEGACY_2COL`) and `manifest_has_entry()` (`mhe_` prefix, returning `1`).
3. Write tests and run red: Implement the assertions in `tests/unit/test_manifest_parsing.test.sh` and run `./tests/unit/test_manifest_parsing.test.sh` to verify the new tests fail against the stubs.
4. Write code and run green: Implement `split_manifest_header()` using literal-tab `${var%%	*}` / `${var#*	}` slicing (avoiding `IFS` tab-collapsing) and `manifest_has_entry()` using an in-shell `IFS= read -r` loop; refactor `read_manifest_metadata()`, `read_manifest_entries()`, `parse_manifest_metadata()`, `add_manifest_entry_to_file()`, `remove_manifest_entry_from_file()`, `lazy_init_mode()`, `get_global_source_repo()`, `get_target_directory()`, `validate_manifest_format()`, `validate_manifest_integrity()`, `show_manifest_integrity_error()`, `get_entity_installed_mode()`, `migrate_from_opposite_mode()`, `cmd_remove_rule()`, `cmd_remove_ruleset()`, and tab-field `cut` callers to use in-process reads and parameter expansion without external `tr`/`wc`/`cut`/`tail`/`grep`/`head` pipelines. Run `./tests/unit/test_manifest_parsing.test.sh`, `./tests/integration/functions/test_manifest_format.test.sh`, `./tests/integration/functions/test_custom_path_operations.test.sh`, `./tests/integration/functions/test_rule_management.test.sh`, `./tests/integration/functions/test_ruleset_commands.test.sh`, and `./tests/integration/test_cli_add_remove.test.sh` to verify green.

### 2. Git Wrapper and Repo-Path Builtin Cleanup — executable

- Files: `ai-rizz`, `tests/unit/test_git_sync_wrappers.test.sh`

1. Stub tests: Create `tests/unit/test_git_sync_wrappers.test.sh` with empty `test_*` functions covering initial clone parent-dir creation and subsequent upstream auto-pull in `git_sync()` and `sync_global_repo()`, `cmd_list --all` picking up newly committed upstream rules via real `git_sync`, and `get_repo_dir()` path derivation inside nested git subdirectories and outside git in paths with spaces without spawning `basename`/`pwd`.
2. Stub interface: Add documented helper `extract_path_basename()` (`epb_` prefix, or stubbed path-stripping helper if extracted; specifically add `repo_cache_is_cloned()` or `ensure_parent_dir()`? Keep interface minimal: add `path_basename()` stub returning empty string? No — avoid artificial dead helpers; test `git_sync` / `sync_global_repo` / `get_repo_dir` directly with a stubbed `git -C` / no-fork `PATH` check!). Wait: to ensure clean TDD red-before-green without dead helpers, test `get_repo_dir`, `git_sync` (existing-clone pull path), and `sync_global_repo` (existing-clone pull path) under a restricted `PATH` containing only `git` (omitting `/usr/bin/basename`, `/usr/bin/dirname`, `/bin/mkdir`, `/bin/pwd`) — existing code fails RED because it forks `basename`, `pwd`, `dirname`, and `mkdir -p` even when the clone already exists!
3. Write tests and run red: Implement `tests/unit/test_git_sync_wrappers.test.sh` (asserting both upstream auto-pull behavior on `cmd_list --all` and zero dependency on `basename`/`dirname`/`mkdir`/`pwd` when the repo cache clone already exists) and run `./tests/unit/test_git_sync_wrappers.test.sh` to verify the restricted-PATH cases fail RED against current `get_repo_dir`, `git_sync`, and `sync_global_repo`.
4. Write code and run green: Update `get_repo_dir()` to use `${grd_git_root##*/}` and `${PWD##*/}`, and update `git_sync()` and `sync_global_repo()` to run `mkdir -p "${dir%/*}"` only when `[ ! -d "${dir}" ]` and `git -C "${dir}" pull >/dev/null` when `[ -d "${dir}" ]`. Run `./tests/unit/test_git_sync_wrappers.test.sh`, `./tests/integration/functions/test_global_sync.test.sh`, and `./tests/integration/functions/test_cache_isolation.test.sh` to verify green.

### 3. Single-Pass Commit-Mode File Index for Dual-Mode Conflict Resolution — executable

- Files: `ai-rizz`, `tests/unit/test_conflict_file_index.test.sh`

1. Stub tests: Create `tests/unit/test_conflict_file_index.test.sh` with empty `test_*` functions covering `build_manifest_mdc_index()` (standalone `.mdc` entries, nested/symlinked `.mdc` files across multiple rulesets, empty/missing manifests, ignoring `.md` commands and skills), back-to-back `sync_all_modes()` staleness check when a rule is removed from `COMMIT_MANIFEST_FILE` while still present in a local ruleset, and standalone `file_exists_in_commit_mode()` freshness outside `sync_all_modes()`.
2. Stub interface: Add documented POSIX stub `build_manifest_mdc_index()` (`bmmi_` prefix, setting `BMMI_FILES=""`) and `_SAM_COMMIT_MDC_FILES=""` global in `ai-rizz`.
3. Write tests and run red: Implement `tests/unit/test_conflict_file_index.test.sh` and run `./tests/unit/test_conflict_file_index.test.sh` to confirm failure against the stub.
4. Write code and run green: Implement `build_manifest_mdc_index()` using in-process entry scanning plus at most one `find "$@" \( -type f -o -type l \) -name "*.mdc"` across ruleset directories in that manifest; update `get_files_from_manifest()` to use `build_manifest_mdc_index()`; refactor `resolve_conflicts()` and `remove_local_entries_deploying_file()` to scan local entries once against the precomputed commit `.mdc` set; and wire `_SAM_COMMIT_MDC_FILES` in `sync_all_modes()` (refreshed right before local-mode `sync_manifest_to_directory` so any commit-mode standalone relocate is reflected, and cleared to `""` before `sync_all_modes` returns so direct `file_exists_in_commit_mode()` calls remain fresh). Run `./tests/unit/test_conflict_file_index.test.sh`, `./tests/integration/functions/test_conflict_resolution.test.sh`, `./tests/integration/functions/test_sync_operations.test.sh`, and `./tests/integration/test_cli_list_sync.test.sh` to verify green.

### 4. Single-Pass `cmd_list` Install Index, Builtin Tree Renderer, and `_readlink_f` Builtins — executable

- Files: `ai-rizz`, `tests/unit/test_list_fast_index.test.sh`

1. Stub tests: Create `tests/unit/test_list_fast_index.test.sh` with empty `test_*` functions covering `build_mode_installed_index()` (direct rule/command/skill/ruleset entries, symlinked rules in ruleset roots and subdirectories, symlinked skills in `rulesets/<r>/skills/`, out-of-repo symlinks excluded, `/tmp` symlinked repo roots), back-to-back `cmd_list` freshness after manifest mutations in the same shell, spaces in entity names, and `_readlink_f` resolving nested relative/absolute symlinks under a restricted `PATH` without `pwd` or `expr`.
2. Stub interface: Add documented POSIX stubs in `ai-rizz` for `build_mode_installed_index()` (`bmii_` prefix, setting `BMII_ITEMS=""`), `cl_print_commands_subtree()` (`cpcs_` prefix), `cl_print_skills_subtree()` (`cpss_` prefix), and `cl_print_ruleset_tree()` (`cprt_` prefix).
3. Write tests and run red: Implement `tests/unit/test_list_fast_index.test.sh` and run `./tests/unit/test_list_fast_index.test.sh` to verify the new tests fail RED against the stubs and current `_readlink_f`.
4. Write code and run green: Update `_readlink_f()` to use `${PWD}` and POSIX `$((_rlf_max_symlinks - 1))` (IEEE Std 1003.1-2017 §2.6.4 Arithmetic Expansion, matching existing `ai-rizz:2478` usage and operator-approved Finding 2); implement `build_mode_installed_index()` reading each active manifest once and running at most one `find "$@" -type l` across installed ruleset directories per active mode; implement `cl_print_commands_subtree()`, `cl_print_skills_subtree()`, and `cl_print_ruleset_tree()` using function-local positional parameters (`set -- "$@" ...` and `shift` / `[ $# -eq 0 ]`) and `LC_ALL=C` pathname globs with zero `mktemp`/`sort`/`grep -c`/`basename`/`expr`; and refactor `cmd_list()` to build the mode indexes once after `git_sync`/`sync_global_repo` and resolve item glyphs in-process. Run `./tests/unit/test_list_fast_index.test.sh`, `./tests/integration/functions/test_list_display.test.sh`, `./tests/integration/functions/test_ruleset_list_display.test.sh`, `./tests/integration/functions/test_skill_list_display.test.sh`, `./tests/integration/functions/test_ruleset_removal_and_structure.test.sh`, and `./tests/integration/functions/test_symlink_security.test.sh`, followed by the full test suite and isolated `/tmp` timing benchmarks.

## Technology Validation

No new technology - validation not required. All changes use standard POSIX `sh` builtins (`read`, `case`, parameter expansion `${var##*/}`, `${var%/*}`, `${var%%	*}`, `${var#*	}`, function-local positional parameters `set --`, and IEEE Std 1003.1 §2.6.4 arithmetic expansion `$((...))`).

## Dependencies

- Unit 3 (`build_manifest_mdc_index`, `resolve_conflicts`) and Unit 4 (`build_mode_installed_index`, `cmd_list`) depend on Unit 1's in-process `read_manifest_entries` and `manifest_has_entry` helpers.
- Unit 4's `cmd_list` end-to-end benchmark builds on Units 1–3.

## Challenges & Mitigations

- POSIX `IFS` tab-collapsing trap in manifest headers: In POSIX `sh`, `<tab>` is `IFS` whitespace, so `IFS='	' read -r a b c d` collapses adjacent tabs (`repo<TAB>target<TAB><TAB>sets` would shift `sets` into field 3) and lumps 5th+ columns into field 4. Mitigation: Unit 1 splits strictly with `${rest%%	*}` and `${rest#*	}` parameter expansion and tests consecutive tabs and 5+ columns explicitly.
- Stale in-memory state across sourced function calls: Many integration tests source `ai-rizz` once and call `cmd_add_*`, `cmd_remove_*`, `cmd_sync`, and `cmd_list` repeatedly in the same shell process, and `sync_manifest_to_directory` for `commit` mode can rewrite `COMMIT_MANIFEST_FILE` mid-sync when relocating a standalone entry. Mitigation: Build `cmd_list` indexes fresh inside each `cmd_list` call (after `git_sync`/`sync_global_repo`), refresh `_SAM_COMMIT_MDC_FILES` right before local-mode sync inside `sync_all_modes`, and clear `_SAM_COMMIT_MDC_FILES=""` before `sync_all_modes` returns.
- Symlinked skills and subdirectory rules inside rulesets: `check_rulesets_for_item` marks both symlinked `.mdc` rules (at ruleset root or nested subdirs) and symlinked skill directories (`rulesets/<r>/skills/<s-name> -> ../../../rules/<s-name>`) as installed, and on macOS `/tmp` is a symlink to `/private/tmp`. Mitigation: Resolve `cl_resolved_repo_dir=$(_readlink_f "${cl_repo_dir}")` once and strip `"${cl_resolved_repo_dir}/"` from every resolved symlink target under installed ruleset directories.
- Arithmetic style rule vs Finding 2 goal: `.cursor/skills/shared/shell-posix-style/SKILL.md` recommends `expr`, whereas `expr` forks a subprocess per count and operator-approved Finding 2 specifically targets eliminating `expr` forks. Mitigation: Use `shift` + `[ $# -eq 0 ]` in tree loops so zero arithmetic is needed there, and use standard POSIX `$((...))` (IEEE Std 1003.1-2017 §2.6.4, already used at `ai-rizz:2478`) only for `cl_hidden_count` and `_rlf_max_symlinks`, verifying `shellcheck --shell=sh ai-rizz` passes cleanly if installed.
- Host environment missing `zsh`: This WSL2 environment does not have `zsh` installed on `PATH`, causing two pre-existing unit suites (`tests/unit/test_zsh_completion.test.sh` and `tests/unit/test_makefile_zsh_install.test.sh`) to fail on baseline `make test-unit`. Mitigation: Neither `completion.zsh`, `install-zsh-completion.sh`, nor `Makefile` is modified by this task; verify every non-zsh unit suite and all 34 integration suites pass 100%.

## Pre-Mortem

- Glob expansion edge cases on empty directories or special characters in `cmd_list`: If a `rules/`, `rulesets/`, `commands/`, or `skills/` directory is empty, POSIX `for x in "${dir}"/*` yields the literal pattern `"${dir}/*"`. Already mitigated in Unit 4 by guarding every glob loop with `[ -e "${x}" ] || [ -L "${x}" ] || continue`, and existing `test_list_empty_*` / `test_list_handles_empty_commands_directory` suites verify empty directories across all four sections.
- `set -e` interaction on empty `read` or non-matching `find`: Under `set -e` (`ai-rizz:23`), a bare `read` at EOF or `grep` with 0 matches aborts the script if not guarded in an `if`/`while`/`||` condition. Plan response: Guard every single-line `read` with `|| var=""` (or `|| return ...`) and every `find` command substitution with `|| true`, and exercise the full CLI subprocess integration suites (`tests/integration/test_*.test.sh`) which run under `#!/bin/sh` + `set -e`.

## Status

- [x] Initialization complete
- [x] Test planning complete (TDD)
- [x] Implementation plan complete
- [x] Technology validation complete
- [x] Pre-Mortem complete
- [ ] Preflight
- [ ] Build
- [ ] QA
