# Task: Speed Up CLI Actions by Cutting Redundant Subprocess Work

* Task ID: speedup-giesen-cli-actions
* Complexity: Level 2
* Type: simple enhancement

Eliminate redundant subprocess forks, temporary file round-trips, repeated manifest re-reads, and \(O(C \times L)\) `find` traversals across `ai-rizz`'s hot CLI paths (`list`, dual-mode `sync`/`resolve_conflicts`, git cache wrappers, and startup/`remove` manifest parsing) using pure POSIX `sh` builtins while keeping observable CLI behavior, auto-pull freshness on `list`/`add`/`sync`, `sync_all_modes` across active modes, symlink sandboxing, command and rule conflict resolution, and legacy 2-column/4-column manifest compatibility intact.

### Intentional Bug-Fix Deltas Over Legacy Implementation

Three edge-case behaviors improve as a direct consequence of replacing `grep` regexes, unquoted word-splitting, and misplaced stderr redirects with POSIX builtins (recorded per Preflight Advisory A6 and QA Advisory Q6):

1. Manifest entry lookup and removal (`manifest_has_entry`, `add_manifest_entry_to_file`, `remove_manifest_entry_from_file`, `cmd_remove_*`, `migrate_from_opposite_mode`, `get_entity_installed_mode`) match literal lines instead of unescaped `grep "^${entry}$"` regular expressions (so `.` in `rules/foo.mdc` no longer matches `rules/fooXmdc`).
2. `cmd_list` iterates catalog rules, commands, and rulesets via newline/positional-parameter splitting instead of unquoted `for x in ${list}`, preserving filenames containing spaces across all sections (not only standalone skills).
3. On a catalog lacking a `rulesets/` directory, `cmd_list` no longer leaks `find: '.../rulesets': No such file or directory` to stderr (baseline placed `2>/dev/null` on `sort` rather than `find`).

## Test Plan (TDD)

### Behaviors to Verify

- Legacy 2-column header parsing: calling `split_manifest_header` on `repo<TAB>target` → sets `SMH_SOURCE_REPO="repo"`, `SMH_TARGET_DIR="target"`, `SMH_RULES_PATH="rules"`, `SMH_RULESETS_PATH="rulesets"`, and `SMH_IS_LEGACY_2COL="true"`.
- Standard 4-column header parsing with spaces: calling `split_manifest_header` on `repo<TAB>my target/dir<TAB>my docs<TAB>my sets` → preserves internal spaces in every field and sets `SMH_IS_LEGACY_2COL="false"`.
- Consecutive tab preservation without `IFS` whitespace collapse: calling `split_manifest_header` on `repo<TAB>target<TAB><TAB>custom_sets` → sets `SMH_RULES_PATH=""` and `SMH_RULESETS_PATH="custom_sets"` rather than shifting `custom_sets` into `SMH_RULES_PATH`.
- Forward-compatible 5+ column header parsing: calling `split_manifest_header` on `repo<TAB>target<TAB>docs<TAB>sets<TAB>future_field` → sets `SMH_RULESETS_PATH="sets"` and ignores trailing columns beyond column 4.
- Unterminated header-only manifest acceptance: calling `read_manifest_metadata` and `parse_manifest_metadata` on a header-only manifest lacking a trailing newline (`printf 'repo\ttarget'`) → succeeds and parses `SOURCE_REPO="repo"` and `TARGET_DIR="target"` without wiping the unterminated line, while a 0-byte file or tabless first line still fails with `Invalid manifest format`.
- Exact literal entry lookup without regex wildcard matching: calling `manifest_has_entry` for `rules/fooXmdc` against a manifest containing `rules/foo.mdc` → returns `1`, while `rules/foo.mdc` returns `0`, header line 1 is never matched as an entry, blank lines are ignored, and a final entry lacking a trailing newline still matches.
- Fresh manifest re-parse across calls in one shell: modifying `ai-rizz.local.skbd` header on disk and re-running `cache_manifest_metadata` → immediately updates `SOURCE_REPO`, `TARGET_DIR`, `RULES_PATH`, and `RULESETS_PATH` without stale values.
- Legacy 2-column header auto-upgrade on entry removal: calling `remove_manifest_entry_from_file` on a 1-tab legacy manifest → removes the target entry and rewrites line 1 to the 4-column format with default `rules` and `rulesets` paths.
- Zero external `basename`/`dirname`/`mkdir` forks on warm git cache & preserved auto-pull on `list`: calling `get_repo_dir`, `git_sync` (when `${REPO_DIR}` exists), and `sync_global_repo` (when `${GLOBAL_REPO_DIR}` exists) with `PATH` restricted to `git` (omitting `basename`, `dirname`, `mkdir`) → succeeds; and committing a new rule to the upstream `file://` repository after `cmd_init` then running `cmd_list --all` with unstubbed `git_sync` → pulls the new commit and lists the newly added rule.
- Commit-mode deploy filename index covers single-file entries of any extension (including `.md` commands) plus recursive `*.mdc` in directory entries: calling `build_commit_deploy_filename_index` on a manifest containing `rules/do-thing.md`, `rules/rule1.mdc`, and `rulesets/r1` → includes `do-thing.md`, `rule1.mdc`, and every `*.mdc` file/symlink inside `rulesets/r1`; and in dual mode when `rules/do-thing.md` is in both `COMMIT_MANIFEST_FILE` and `LOCAL_MANIFEST_FILE`, running `sync_all_modes` → prunes `rules/do-thing.md` from `LOCAL_MANIFEST_FILE` and deploys `do-thing.md` only to `.cursor/commands/shared/`, not `.cursor/commands/local/`.
- Non-staleness of commit deploy filename index across `sync_all_modes` runs: running `sync_all_modes` in dual mode suppresses a conflicting local ruleset `.mdc` file in favor of commit mode, and after removing that rule from `COMMIT_MANIFEST_FILE` and calling `sync_all_modes` again in the same shell → redeploys the local ruleset's copy to `.cursor/rules/local/`; calling `file_exists_in_commit_mode` directly outside `sync_all_modes` reflects edits to `COMMIT_MANIFEST_FILE` immediately.
- Single-pass `cmd_list` mode index fidelity, symlink basename parity, and `_readlink_f` zero-`expr` execution: calling `build_mode_installed_index` and `cmd_list` with direct entries, symlinked `.mdc` rules in ruleset roots and subdirectories, aliased symlinks (`rulesets/r/alias.mdc -> ../../rules/foo.mdc`), symlinked embedded skills under `rulesets/<r>/skills/`, and out-of-repo symlinks → marks in-repo symlinks whose basename matches their target basename as installed with `commit > local > global > uninstalled` precedence against `cl_repo_dir`, does not mark `foo.mdc` installed via `alias.mdc`, skips out-of-repo symlinks, reflects manifest edits on a subsequent `cmd_list` call in the same shell, and resolves `_readlink_f` chains when `expr` is absent from `PATH` (`ls` retained).

### Test Infrastructure

- Framework: `shunit2` (`./shunit2` at repository root) with shared setup helpers in `tests/common.sh`
- Test location:
  - `tests/unit/` (`make test-unit`) for fast pure helper checks
  - `tests/integration/functions/` (`make test-integration`) for suites driving `cmd_*`, `sync_all_modes`, real temp git clones/pulls, and ruleset symlinks
- Conventions: POSIX `#!/bin/sh` scripts named `test_<feature>.test.sh` with `test_<behavior>()` functions, isolated `mktemp -d` `HOME` and working directories in `setUp`/`tearDown`, explicit `PATH` save/restore around any restricted-`PATH` call, explicit `return 0` at end of tests whose final check is negated, and `--no-gpg-sign` on all git commits
- New test files:
  - `tests/unit/test_manifest_parsing.test.sh`
  - `tests/integration/functions/test_git_sync_wrappers.test.sh`
  - `tests/integration/functions/test_conflict_file_index.test.sh`
  - `tests/integration/functions/test_list_fast_index.test.sh`

## Implementation Plan

### 1. In-Shell Manifest Parsing and Entry Lookup — executable [COMPLETE]

- Files: `ai-rizz`, `tests/unit/test_manifest_parsing.test.sh`

1. [x] Stub tests: Create `tests/unit/test_manifest_parsing.test.sh` sourcing `tests/common.sh` and `ai-rizz` with empty `test_*` functions covering `split_manifest_header` (2-column legacy, 4-column with spaces, consecutive tabs, 5-column forward compatibility), `manifest_has_entry` (exact match, dot non-wildcard, header exclusion, blank lines, missing trailing newline), unterminated header-only manifest parsing in `read_manifest_metadata` / `parse_manifest_metadata`, fresh `cache_manifest_metadata` re-parse after file edit, and 1-tab upgrade in `remove_manifest_entry_from_file`.
2. [x] Stub interface: Add documented POSIX stubs in `ai-rizz` for `split_manifest_header()` (`smh_` prefix, setting `SMH_SOURCE_REPO=""`, `SMH_TARGET_DIR=""`, `SMH_RULES_PATH=""`, `SMH_RULESETS_PATH=""`, `SMH_IS_LEGACY_2COL="false"`) and `manifest_has_entry()` (`mhe_` prefix, returning `1`).
3. [x] Write tests and run red: Implement the assertions in `tests/unit/test_manifest_parsing.test.sh` and run `./tests/unit/test_manifest_parsing.test.sh` to verify the `split_manifest_header` and `manifest_has_entry` tests fail RED against the stubs (characterization checks of existing `cache_manifest_metadata` / `remove_manifest_entry_from_file` behavior may pass at this stage).
4. [x] Write code and run green: Implement `split_manifest_header()` using literal-tab `${var%%	*}` / `${var#*	}` slicing and `manifest_has_entry()` using an in-shell `while IFS= read -r mhe_line || [ -n "${mhe_line}" ]` loop; refactor `read_manifest_metadata()` (preserving default-`IFS` `rmm_first_line=""; read -r rmm_first_line < "${rmm_manifest_file}" || [ -n "${rmm_first_line}" ] || true` so leading/trailing whitespace trims identically while unterminated headers survive), `read_manifest_entries()`, `parse_manifest_metadata()`, `add_manifest_entry_to_file()`, `remove_manifest_entry_from_file()`, `lazy_init_mode()`, `get_global_source_repo()`, `get_target_directory()`, `validate_manifest_format()`, `validate_manifest_integrity()`, `show_manifest_integrity_error()`, `get_entity_installed_mode()`, `migrate_from_opposite_mode()`, `cmd_remove_rule()`, `cmd_remove_ruleset()`, and tab-field `cut` callers to use in-process reads and parameter expansion without external `tr`/`wc`/`cut`/`tail`/`grep`/`head` pipelines. Run `./tests/unit/test_manifest_parsing.test.sh`, `./tests/integration/functions/test_manifest_format.test.sh`, `./tests/integration/functions/test_custom_path_operations.test.sh`, `./tests/integration/functions/test_error_handling.test.sh`, `./tests/integration/functions/test_rule_management.test.sh`, `./tests/integration/functions/test_ruleset_commands.test.sh`, and `./tests/integration/test_cli_add_remove.test.sh` to verify green.

### 2. Git Wrapper and Repo-Path Builtin Cleanup — executable [COMPLETE]

- Files: `ai-rizz`, `tests/integration/functions/test_git_sync_wrappers.test.sh`

1. [x] Stub tests: Create `tests/integration/functions/test_git_sync_wrappers.test.sh` with empty `test_*` functions covering: (a) `get_repo_dir()`, warm-cache `git_sync()`, and warm-cache `sync_global_repo()` succeeding when `PATH` is explicitly saved, restricted to a stub bin containing only `git`, and restored afterward (commented as a deliberate zero-fork guard omitting `basename`, `dirname`, and `mkdir`); (b) initial clone parent-directory creation when `${REPO_DIR}` / `${GLOBAL_REPO_DIR}` are absent; and (c) `cmd_list --all` with unstubbed `git_sync` pulling and displaying a new `.mdc` rule committed to the upstream `file://` repository after `cmd_init`.
2. [x] Stub interface: No new production function signatures required; `get_repo_dir()`, `git_sync()`, and `sync_global_repo()` retain their existing signatures and contracts.
3. [x] Write tests and run red: Implement `tests/integration/functions/test_git_sync_wrappers.test.sh` and run `./tests/integration/functions/test_git_sync_wrappers.test.sh` to confirm the restricted-`PATH` warm-cache tests fail RED (because current `get_repo_dir`, `git_sync`, and `sync_global_repo` invoke external `basename`, `dirname`, and `mkdir`), while the clone/auto-pull characterization checks stay green.
4. [x] Write code and run green: Update `get_repo_dir()` to use `${grd_git_root##*/}` and `${PWD##*/}`, and update `git_sync()` and `sync_global_repo()` to run `mkdir -p "${dir%/*}"` only inside the `[ ! -d "${dir}" ]` clone branch and `git -C "${dir}" pull >/dev/null` when `[ -d "${dir}" ]`. Run `./tests/integration/functions/test_git_sync_wrappers.test.sh`, `./tests/integration/functions/test_global_sync.test.sh`, and `./tests/integration/functions/test_cache_isolation.test.sh` to verify green.

### 3. Single-Pass Commit Deploy Filename Index for Dual-Mode Conflict Resolution — executable [COMPLETE]

- Files: `ai-rizz`, `tests/integration/functions/test_conflict_file_index.test.sh`

1. [x] Stub tests: Create `tests/integration/functions/test_conflict_file_index.test.sh` with empty `test_*` functions covering `build_commit_deploy_filename_index()` (emitting basenames of all single-file entries of any extension — including `.md` commands — plus basenames of all `*.mdc` regular files and symlinks recursively under directory entries, and handling missing/empty manifests), dual-mode `.md` command conflict resolution (`rules/do-thing.md` in both commit and local modes pruned from `LOCAL_MANIFEST_FILE` and excluded from `.cursor/commands/local/`), back-to-back `sync_all_modes()` staleness check when a conflicting `.mdc` rule is removed from `COMMIT_MANIFEST_FILE` while still in a local ruleset, and standalone `file_exists_in_commit_mode()` freshness outside `sync_all_modes()`.
2. [x] Stub interface: Add documented POSIX stub `build_commit_deploy_filename_index()` (`bcdfi_` prefix, setting `BCDFI_FILES=""`) and `_SAM_COMMIT_FILES=""` global in `ai-rizz`.
3. [x] Write tests and run red: Implement `tests/integration/functions/test_conflict_file_index.test.sh` and run `./tests/integration/functions/test_conflict_file_index.test.sh` to confirm the `build_commit_deploy_filename_index()` assertions fail RED against the stub.
4. [x] Write code and run green: Implement `build_commit_deploy_filename_index()` emitting `${entry##*/}` for every `[ -f "${source_path}" ]` entry (any extension) plus `${match##*/}` from at most one `find "$@" \( -type f -o -type l \) -name "*.mdc"` across `[ -d "${source_path}" ]` entries; delete now-uncalled `get_files_from_manifest()` and `remove_local_entries_deploying_file()` so `resolve_conflicts()` and `file_exists_in_commit_mode()` share `build_commit_deploy_filename_index()` as a single source of truth; refactor `resolve_conflicts()` to scan local entries once against the precomputed commit filename set; and wire `_SAM_COMMIT_FILES` in `sync_all_modes()` (refreshed right before local-mode `sync_manifest_to_directory` so any commit-mode standalone relocate is reflected, and cleared to `""` before `sync_all_modes` returns so direct `file_exists_in_commit_mode()` calls remain fresh). Run `./tests/integration/functions/test_conflict_file_index.test.sh`, `./tests/integration/functions/test_conflict_resolution.test.sh`, `./tests/integration/functions/test_command_sync.test.sh`, `./tests/integration/functions/test_sync_operations.test.sh`, and `./tests/integration/test_cli_list_sync.test.sh` to verify green.

### 4. Single-Pass `cmd_list` Install Index, Builtin Tree Renderer, and `_readlink_f` Builtins — executable [COMPLETE]

- Files: `ai-rizz`, `tests/integration/functions/test_list_fast_index.test.sh`

1. [x] Stub tests: Create `tests/integration/functions/test_list_fast_index.test.sh` with empty `test_*` functions covering `build_mode_installed_index()` (direct rule/command/skill/ruleset entries, symlinked rules in ruleset roots and subdirectories, symlinked skills in `rulesets/<r>/skills/`, aliased symlinks `alias.mdc -> ../../rules/foo.mdc` NOT marking `foo.mdc` installed, out-of-repo symlinks excluded, and ruleset lookup anchored to `cl_repo_dir`), back-to-back `cmd_list` freshness after manifest mutations in the same shell, spaces in rule/command/skill/ruleset names, and `_readlink_f` resolving nested relative/absolute symlinks under an explicitly saved/restored `PATH` containing `ls` but omitting `expr` (commented as a deliberate zero-`expr` guard).
2. [x] Stub interface: Add documented POSIX stubs in `ai-rizz` for `build_mode_installed_index()` (`bmii_` prefix, setting `BMII_ITEMS=""`), `cl_print_commands_subtree()` (`cpcs_` prefix), `cl_print_skills_subtree()` (`cpss_` prefix), and `cl_print_ruleset_tree()` (`cprt_` prefix).
3. [x] Write tests and run red: Implement `tests/integration/functions/test_list_fast_index.test.sh` and run `./tests/integration/functions/test_list_fast_index.test.sh` to verify the `build_mode_installed_index`, space-in-rule-name `cmd_list`, and restricted-`PATH` `_readlink_f` tests fail RED against the stubs and current `ai-rizz`.
4. [x] Write code and run green: Update `_readlink_f()` to use `${PWD}` and POSIX `$((_rlf_max_symlinks - 1))` (IEEE Std 1003.1-2017 §2.6.4 Arithmetic Expansion, matching existing `ai-rizz:2478` usage and operator-approved Finding 2); implement `build_mode_installed_index()` reading each active manifest once and running at most one `find "$@" -type l` across `${cl_repo_dir}/${entry}` ruleset directories per active mode, recording `rel="${target#"${cl_repo_dir}/"}"` only when `target` starts with `"${cl_repo_dir}/"` and `${slink##*/}` equals `${rel##*/}`; implement `cl_print_commands_subtree()`, `cl_print_skills_subtree()`, and `cl_print_ruleset_tree()` using function-local positional parameters (`set -- "$@" ...` and `shift` / `[ $# -eq 0 ]`) and `LC_ALL=C` globs (`.[!.]*`, `..?*`, `*`) with exact `[ -f "${x}" ] && [ ! -L "${x}" ]` / `[ -d "${x}" ] && [ ! -L "${x}" ]` guards matching `find` semantics; and refactor `cmd_list()` to run its 4 top-level `find -maxdepth 1 ... | sort` catalog queries once, iterate results in-process without per-row `basename`/`sed`/`mktemp`/`expr`, and resolve item glyphs against the prebuilt mode indexes. Run `./tests/integration/functions/test_list_fast_index.test.sh`, `./tests/integration/functions/test_list_display.test.sh`, `./tests/integration/functions/test_ruleset_list_display.test.sh`, `./tests/integration/functions/test_skill_list_display.test.sh`, `./tests/integration/functions/test_ruleset_removal_and_structure.test.sh`, and `./tests/integration/functions/test_symlink_security.test.sh`, run all applicable unit and integration suites, and run an isolated `/tmp` side-by-side differential + timing verification comparing `git show 09ea3f3:ai-rizz` against working-tree `ai-rizz`.

## Technology Validation

No new technology - validation not required. All changes use standard POSIX `sh` builtins (`read`, `case`, parameter expansion `${var##*/}`, `${var%/*}`, `${var%%	*}`, `${var#*	}`, function-local positional parameters `set --`, and IEEE Std 1003.1 §2.6.4 arithmetic expansion `$((...))`).

## Dependencies

- Unit 3 (`build_commit_deploy_filename_index`, `resolve_conflicts`) and Unit 4 (`build_mode_installed_index`, `cmd_list`) depend on Unit 1's in-process `read_manifest_entries` and `manifest_has_entry` helpers.
- Unit 4's side-by-side differential and timing verification builds on Units 1–3.

## Challenges & Mitigations

- POSIX `IFS` tab-collapsing trap in manifest headers: In POSIX `sh`, `<tab>` is `IFS` whitespace, so `IFS='	' read -r a b c d` collapses adjacent tabs (`repo<TAB>target<TAB><TAB>sets` would shift `sets` into field 3) and lumps 5th+ columns into field 4. Mitigation: Unit 1 keeps default-`IFS` `read -r` on line 1 (preserving legacy leading/trailing whitespace trimming) and splits strictly with `${rest%%	*}` and `${rest#*	}` parameter expansion, testing consecutive tabs and 5+ columns explicitly.
- Unterminated final lines in `read`: `read -r x < f || x=""` wipes `$x` when a 1-line header has no trailing newline because `read` populates `$x` and exits `1` on EOF. Mitigation: Initialize `x=""` before `read` and guard with `read -r x < f || [ -n "${x}" ] || true` (and `while IFS= read -r l || [ -n "${l}" ]` in loops), tested explicitly in Unit 1.
- Dual-mode `.md` command conflicts: `get_files_from_manifest` includes basenames of all single-file entries (including `.md` commands) so `resolve_conflicts` and `file_exists_in_commit_mode` enforce commit-wins for commands as well as `.mdc` rules. Mitigation: Unit 3's `build_commit_deploy_filename_index` preserves exact `get_files_from_manifest` coverage and adds an explicit dual-mode `.md` command test.
- Stale in-memory state across sourced function calls: Integration suites source `ai-rizz` once and call `cmd_*` and `sync_all_modes` repeatedly in the same shell, and commit-mode `sync_manifest_to_directory` can rewrite `COMMIT_MANIFEST_FILE` mid-sync on standalone relocate. Mitigation: Build `cmd_list` indexes fresh inside each `cmd_list` call after `git_sync`/`sync_global_repo`, refresh `_SAM_COMMIT_FILES` right before local-mode sync inside `sync_all_modes`, and clear `_SAM_COMMIT_FILES=""` before `sync_all_modes` returns.
- Symlinked ruleset item fidelity: `check_rulesets_for_item` requires both `${slink##*/}` = `${item##*/}` and `_readlink_f "${slink}"` = `${cl_repo_dir}/${item}`. Mitigation: Unit 4 preserves both predicates and anchors every active mode's ruleset check to `cl_repo_dir`.
- Arithmetic style rule vs Finding 2 goal: `.cursor/skills/shared/shell-posix-style/SKILL.md` recommends `expr`, whereas `expr` forks a subprocess per count and operator-approved Finding 2 specifically targets eliminating `expr` forks. Mitigation: Use `shift` + `[ $# -eq 0 ]` in tree loops so zero arithmetic is needed there, and use standard POSIX `$((...))` (IEEE Std 1003.1-2017 §2.6.4, already used at `ai-rizz:2478`) only for `cl_hidden_count` and `_rlf_max_symlinks`.
- Host environment missing `zsh`: This WSL2 environment does not have `zsh` installed on `PATH`, causing two pre-existing unit suites (`tests/unit/test_zsh_completion.test.sh` and `tests/unit/test_makefile_zsh_install.test.sh`) to fail on baseline `make test-unit`. Mitigation: Neither `completion.zsh`, `install-zsh-completion.sh`, nor `Makefile` is modified by this task; verify every non-zsh unit suite and all integration suites pass 100%.

## Pre-Mortem

- Subtle output divergence on obscure catalog shapes (aliased symlinks, symlinked files in `rules/`, empty directories, dual-mode commands): Plan response: In addition to matching `find` file/dir predicates and symlink basename checks in Unit 4, run an ephemeral side-by-side `/tmp` differential check in Unit 4 comparing `09ea3f3:ai-rizz` vs working-tree `ai-rizz` across stdout, stderr, exit codes, manifests, and deployed `.cursor/` trees.
- `set -e` interaction on EOF `read` or empty `find` under CLI execution: Plan response: Initialize target variables to `""` before `read` and guard with `|| [ -n "${var}" ] || true`, guard `find` substitutions with `|| true`, and run all CLI subprocess suites (`tests/integration/test_*.test.sh`) under `#!/bin/sh` + `set -e`.

## Status

- [x] Initialization complete
- [x] Test planning complete (TDD)
- [x] Implementation plan complete
- [x] Technology validation complete
- [x] Pre-Mortem complete
- [x] Preflight
- [x] Build
- [x] QA

## QA Results (Re-Run)

**Result:** PASS (advisories only).

Independently verified on this run:

- `make test-integration` passes 37/37. `make test-unit` passes 6/8. The 2 failures are the documented zsh suites (no `zsh` on this host).
- `shellcheck --shell=sh -S warning` on `ai-rizz` reports only the same 4 warnings as `09ea3f3:ai-rizz`. There are no new warnings, and the 4 new test files are clean.
- Q1 was reproduced as fixed through the real CLI in an isolated `/tmp` sandbox. `init` with a bad URL fails and leaves only the parent cache directory. A retry of `init` with a valid URL then succeeds, and `list` works.
- Q2 is fixed. `get_files_from_manifest()`, `remove_local_entries_deploying_file()`, `is_installed()`, and `check_rulesets_for_item()` have no remaining definitions or callers.
- Q3 is fixed. All 5 `Invalid manifest format` sites go through `read_manifest_header_line()` / `print_invalid_manifest_format_error()`. The `%b` formatting matches `error()`, so `read_manifest_metadata` output is unchanged.
- Q5 is fixed. The `_readlink_f` test now uses a `cd -P ... && pwd` oracle.
- Q6 is documented under Intentional Bug-Fix Deltas.
- `resolve_conflicts()` and `file_exists_in_commit_mode()` were compared against the baseline source. The set of entries pruned is the same: local single files whose basename collides, and local directories only when the exact entry is also in commit mode and any file or symlink basename collides. The quoted `case` patterns make basename matching literal.
- A side-by-side `/tmp` differential compared `09ea3f3:ai-rizz` and HEAD in dual mode. The catalog included symlinked, aliased, nested, and out-of-repo ruleset links, `commands/` and `skills/` magic subdirectories, a dotfile rule, a hidden ruleset, a `.md` command in both modes, `x.mdc` / `x-y.mdc` ordering, and a rule name containing a space. It ran `init`, `add`, `list`, `list --all`, `sync`, and `remove`. Stderr, manifests, and the deployed `.cursor/` tree are byte-identical. Stdout differs only as Intentional Bug-Fix Delta #2 predicts (`c d.mdc` is shown as one row, not as `c` and `d.mdc`).

### Advisory

- **R1 - Documentation:** Delta #2 also changes the `N available, not shown` footer count when a hidden catalog row has a space in its name (the baseline counted each word as one row). This follows directly from the documented delta, so no action is required. Optionally add one clause to Delta #2.
- **R2 - Integrity:** The comment at `ai-rizz` `build_mode_installed_index` ("Match legacy check_rulesets_for_item: ...") names a function that no longer exists. It is a provenance comment. Optionally restate it as the constraint only (symlink basename must equal target basename).
- **R3 - KISS:** Q4 was declined (the `case` newline-splitting loop is still repeated). This is acceptable because it is correct and does not fork.
- **R4 - Test design:** Q7 (the restricted-`PATH` zero-fork guards) was accepted at Preflight. No action needed.

## QA Results (Prior Run — Addressed in Build Rework)

**Prior Result:** FAIL. Addressed Q1, Q2, and Advisories Q3, Q5, Q6 in Build rework; ready for QA re-run.

Independently verified: `make test-integration` passes 37/37. `make test-unit` passes 6/8, and the 2 failures are the documented zsh suites (no `zsh` on this host).

### Must Fix Before Acceptance

- [x] **Q1 - Integrity/Regression (blocking): a failed cold clone permanently breaks init.** Fixed `git_sync()` and `sync_global_repo()` to strip any trailing slash (`${dir%/}`), compute `parent="${dir%/*}"`, and run `mkdir -p "${parent}"` only when `[ -n "${parent}" ] && [ "${parent}" != "${dir}" ]`, never pre-creating `${REPO_DIR}` or `${GLOBAL_REPO_DIR}`. Added `test_failed_cold_clone_leaves_no_cache_dir_and_allows_retry` in `tests/integration/functions/test_git_sync_wrappers.test.sh` (verified RED before fix, GREEN after fix across `git_sync`, `sync_global_repo`, and `cmd_init` retry).
- [x] **Q2 - YAGNI/DRY: dead, duplicated conflict logic.** Deleted unused `get_files_from_manifest()` and `remove_local_entries_deploying_file()` from `ai-rizz`.

### Advisory

- **Q3 - DRY:** The in-shell header read plus a hand-copied `printf "Error: Invalid manifest format in %s: ..."` (which mirrors `read_manifest_metadata` + `error()`) is repeated in `remove_manifest_entry_from_file()`, `parse_manifest_metadata()`, and twice in `get_target_directory()`. One in-shell helper, for example one that sets a result variable and returns 1 after printing the message, would remove four copies of the message text and the `%b`-vs-`%s` formatting drift from `error()`.
- **Q4 - KISS:** The manual `case "${rest}" in *'<newline>'*) x="${rest%%<newline>*}" ...` newline-splitting loop appears about 10 times. It is correct and needs no subprocess, but `while IFS= read -r x; do ...; done <<EOF` with `${var}` in the heredoc is also in-shell and much shorter. Optional.
- **Q5 - Test quality:** `test_readlink_f_resolves_nested_symlinks_without_expr` computes `expected_path` with `_readlink_f` itself, the function under test, so it is its own oracle. Assert the literal resolved path (`cd -P` of `${chain_dir}/real_dir/nested` + `/target.txt`) instead.
- **Q6 - Undocumented benign delta:** On a catalog without a `rulesets/` directory, the baseline `cmd_list` leaked `find: '.../rulesets': No such file or directory` to stderr because `2>/dev/null` was on `sort`, not `find`. HEAD fixes this. It is an improvement, but add it to "Intentional Bug-Fix Deltas" so the "byte-identical stderr" claim stays accurate.
- **Q7 - Test design (accepted at Preflight):** The restricted-`PATH` zero-fork tests are implementation-shape guards. They go red only when someone reintroduces `basename`/`dirname`/`mkdir`/`expr`, not when user-visible behavior breaks. They are kept as deliberate performance guards, commented as such. No action needed.
