# Current Task: speedup-giesen-cli-actions (Rework)

**Complexity:** Level 1

## PR #56 Rework Fixes

1. **`tests/unit/test_manifest_parsing.test.sh` (`test_manifest_has_entry_exact_and_dot_literal`, PR #56 Item 9)**
   - **What broke & why:** The negative regex-wildcard check stored `rules/foo.mdc` in the manifest and queried `manifest_has_entry` for `rules/fooXmdc`, which even an unescaped `grep "^${query}$"` rejects because the query has `X` rather than `.`.
   - **What changed:** Added `${TEST_DIR}/regex_trap.skbd` containing `rules/fooXmdc` and asserted `manifest_has_entry` returns non-zero when queried for `rules/foo.mdc` (verified RED under `grep` regex mutation, GREEN on HEAD).

2. **`tests/unit/test_manifest_parsing.test.sh` (`test_read_manifest_header_line_validates_without_exiting`, PR #56 Item 10)**
   - **What broke & why:** Calling `bad_err=$(read_manifest_header_line "${bad_file}" 2>&1)` ran inside a command-substitution subshell, so an accidental `exit 1` inside `read_manifest_header_line` produced the same status `1` and stderr as `return 1`.
   - **What changed:** Executed `read_manifest_header_line` inside a probe subshell that prints `RETURNED:${probe_rc}` afterward (capturing stderr to `${TEST_DIR}/rmhl_bad.err`), asserting `RETURNED:1` so `exit 1` fails RED (verified via `/tmp` mutation).

3. **`tests/integration/functions/test_list_fast_index.test.sh` (`test_cmd_list_fresh_after_manifest_mutations_in_same_shell`, PR #56 Item 12)**
   - **What broke & why:** All four `outN=$(cmd_list --all)` calls ran in command-substitution subshells, discarding shell-level globals after each call so a regression caching `cmd_list` indexes across calls in one shell would still pass.
   - **What changed:** Invoked `cmd_list --all > "${list_out_file}"` directly in the current shell across all four calls and read `${list_out_file}` for assertions (verified RED under a cached-index `/tmp` mutation, GREEN on HEAD).

## Files Affected
- `tests/unit/test_manifest_parsing.test.sh`
- `tests/integration/functions/test_list_fast_index.test.sh`

## QA Results (2026-12-14) - PASS

- **Completeness:** Items 9, 10, and 12 are fully implemented. `ai-rizz` and other production code are untouched, and no project docs needed updating.
- **Independent mutation verification:** Three mutants were built in `/tmp`: a `grep "^${query}$"` lookup in `manifest_has_entry`, `exit 1` in `read_manifest_header_line`, and an `_QA_CL_CACHED` guard that reuses `cmd_list` indexes across calls. Each mutant fails the HEAD tests and passes the `998dc74` versions, so each fix closes a real gap.
- **Suites:** `make test-integration` 37/37. `make test-unit` 6/8; the 2 failures are the zsh-dependent suites, and zsh is not on PATH. ShellCheck (`--shell=sh`) is clean on both modified suites.
- **Advisory A1 (non-blocking):** The Item 9 comment says "literal '=' rejects it", which describes the implementation rather than the contract. It is harmless but will go stale if `manifest_has_entry` changes how it compares.
- **Advisory A2 (non-blocking):** Running `cmd_list` in the test shell leaves its globals set for later shunit2 test functions in the same process. HEAD resets those globals, so nothing changes today. Under a caching regression, `test_cmd_list_preserves_spaces_and_dotfile_sort_order` also fails. That is extra failure noise, not a false pass.
- **KISS/DRY:** The four `cmd_list --all > file; outN=$(cat file)` pairs repeat, but the `outN` values feed the failure messages. Acceptable as-is.
