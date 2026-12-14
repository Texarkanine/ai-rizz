# Project Brief

## User Story

As an `ai-rizz` user working in repositories with rules, commands, skills, and rulesets (including on WSL2), I want `ai-rizz` CLI actions — especially `ai-rizz list` — to stop doing redundant subprocess and filesystem work so that output renders near-instantly without sacrificing upstream freshness or manifest-parsing reliability.

## Use-Cases

### Fast Inventory and Catalog Listing

Running `ai-rizz list` or `ai-rizz list --all` pulls upstream changes as today so newly added upstream items appear immediately, then renders the inventory or full catalog and ruleset trees without line-by-line stutter from repeated manifest reads, recursive `find` scans, temporary files, and per-row external binaries.

### Efficient Dual-Mode Conflict Resolution

Running `ai-rizz sync`, `ai-rizz add`, or `ai-rizz remove` when both `commit` and `local` modes are active computes commit-mode deployed filenames and local ruleset expansions without \(O(C \times L)\) repeated `find` traversals and commit-manifest re-expansions per local file.

### Fast, Backwards-Compatible Manifest Parsing and Removal

Every `ai-rizz` invocation continues to parse active manifests from disk so operations always reflect current manifest state, including legacy 2-column (`source_repo<TAB>target_dir`) and 4-column (`source_repo<TAB>target_dir<TAB>rules_path<TAB>rulesets_path`) headers, while avoiding repeated `tr`/`wc`/`cut`/`tail`/`grep` process pipelines on startup and during `remove`.

## Requirements

1. Cut Finding 1 (`cmd_list` → `is_installed` / `check_rulesets_for_item`): read active manifests once and resolve symlinks across installed rulesets once per active mode before printing, replacing per-item manifest `tail | grep` pipelines and recursive ruleset `mktemp` + `find` walks with in-shell lookups.
2. Cut Finding 2 (`cmd_list` catalog discovery, ruleset tree printer, and `_readlink_f`): eliminate per-row and per-tree-node external process forks (`basename`, `sed`, `expr`, `pwd`, and unnecessary `mktemp`/`grep -c` round-trips) in favor of POSIX shell builtins while preserving identical output and symlink safety boundaries.
3. Cut Finding 3 at reduced scope (`git_sync`, `sync_global_repo`, and git invocations): keep auto-pulling on `list`, `add`, and `sync` so users always see new upstream items without surprise staleness, while eliminating avoidable wrapper overhead around git operations (such as redundant `dirname`/`mkdir -p` when cache clones already exist, subshell `cd && git pull` where `git -C` suffices, or redundant `git rev-parse` calls).
4. Preserve `sync_all_modes` across all active modes on `add`, `remove`, and `sync` (Finding 4 struck by operator as a deliberate upstream-freshness guarantee).
5. Cut Finding 5 (`resolve_conflicts`, `remove_local_entries_deploying_file`, `file_exists_in_commit_mode`): compute commit-mode deployed `.mdc` filenames once per `sync_all_modes` pass and avoid re-running `get_files_from_manifest` on every local `.mdc` file or running per-commit-file `mktemp` + `find` loops over local rulesets.
6. Cut Finding 6 (`read_manifest_metadata`, `parse_manifest_metadata`, `read_manifest_entries`, `add_manifest_entry_to_file`, `remove_manifest_entry_from_file`, `cmd_remove_rule`, `cmd_remove_ruleset`): audit historical manifest-parsing requirements in git history and stockroom records first, then replace multi-process `tr`/`wc`/`cut`/`tail`/`grep` pipelines and repeated per-candidate manifest re-reads with POSIX in-shell parsing while preserving every format, whitespace, empty-line, and backwards-compatibility contract and continuing to parse manifests fresh on every invocation.

## Constraints

1. Strict POSIX `sh` compliance (`#!/bin/sh`, `LC_ALL=C`, no bash-isms).
2. Observable CLI behavior, output formatting, exit codes, warnings, symlink security checks, upstream auto-pulling on `list`/`add`/`sync`, `sync_all_modes` across active modes, and legacy 2-column/4-column manifest compatibility must remain intact.
3. Follow TDD (`always-tdd.mdc`) and `/speedup-giesen`: existing unit and integration tests should pass unchanged (aside from removing any genuinely white-box change-detector if encountered), adding targeted regression tests first only where a new in-memory reuse shortcut could introduce staleness or edge-case drift not caught by the existing suite.
4. Never execute `ai-rizz` against the project directory itself; run tests or isolated `/tmp` sandboxes only.

## Acceptance Criteria

1. `ai-rizz list` and `ai-rizz list --all` produce byte-identical output for rules, commands, standalone skills, rulesets (including symlinked rules and symlinked embedded skills), and hidden-item footers while eliminating per-item manifest/ruleset `find` storms and per-row subprocess forks.
2. `list` continues to pull upstream changes automatically so newly added upstream rules/skills/rulesets appear immediately on `ai-rizz list` / `ai-rizz list --all`.
3. `add` and `remove` continue to run `sync_all_modes` across all active modes.
4. Dual-mode (`commit` + `local`) conflict resolution and sync produce identical manifest and deployed-file results without re-expanding `COMMIT_MANIFEST_FILE` per local file.
5. Manifest header parsing and entry read/add/remove helpers preserve all historical format, corruption-detection, and backwards-compatibility behaviors verified from git history, stockroom records, and existing test suites.
6. All applicable unit and integration test suites pass, and isolated `/tmp` timing measurements report observed speedup multipliers on the targeted surfaces.

## Rework (PR #56 Review Triage & Follow-up Issues)

1. Fix the 3 actionable test-toothiness findings from PR #56 review without changing `ai-rizz` production behavior:
   - **Item 9 (`tests/unit/test_manifest_parsing.test.sh`):** In `test_manifest_has_entry_exact_and_dot_literal`, add a fixture containing `rules/fooXmdc` and assert `manifest_has_entry` returns non-zero when queried for `rules/foo.mdc` so regex `.` wildcarding in the query argument is genuinely caught.
   - **Item 10 (`tests/unit/test_manifest_parsing.test.sh`):** In `test_read_manifest_header_line_validates_without_exiting`, invoke `read_manifest_header_line` on the invalid manifest in a way that verifies execution continues after `return 1` (distinguishing `return 1` from `exit 1`).
   - **Item 12 (`tests/integration/functions/test_list_fast_index.test.sh`):** In `test_cmd_list_fresh_after_manifest_mutations_in_same_shell`, invoke `cmd_list --all > "${out_file}"` directly in the current shell rather than inside `$(cmd_list --all)` command-substitution subshells so shell state persists across all four calls.
2. Reply on PR #56 to each dismissed review comment/review explaining the disposition, and resolve the dismissed review threads on GitHub.
3. Push the updated branch to PR #56 (`origin/faster`).
4. Open two separate GitHub issues on `Texarkanine/ai-rizz` for sunsetting legacy compatibility layers (explicitly keeping `-s|--skibidi`):
   - **Legacy A:** Sunset pre-`v1.0.0` 2-column manifest header support (`source_repo<TAB>target_dir`).
   - **Legacy B:** Sunset `v1.1.0`/`v2.0.0` no-op `--hook-based-ignore` flag on `ai-rizz init`.
