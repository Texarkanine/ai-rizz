#!/bin/sh
#
# test_conflict_file_index.test.sh - Integration tests for commit deploy filename index
#
# Verifies build_commit_deploy_filename_index() covers single-file entries of
# any extension (.md commands and .mdc rules) plus recursive *.mdc files and
# symlinks in directory entries, guards zero-directory manifests from scanning
# $PWD, enforces dual-mode command conflict resolution, and avoids stale cached
# state across repeated sync_all_modes() and file_exists_in_commit_mode() calls.
#
# Dependencies: shunit2, common test utilities
# Usage: sh tests/integration/functions/test_conflict_file_index.test.sh

# shellcheck disable=SC1091
. "$(dirname "$0")/../../common.sh"

source_ai_rizz

# Verify index includes single-file .md and .mdc basenames and recursive ruleset *.mdc files/symlinks
test_build_commit_deploy_filename_index_covers_rules_commands_and_rulesets() {
	echo "# Do Thing" > "${REPO_DIR}/rules/do-thing.md"
	mkdir -p "${REPO_DIR}/rulesets/ruleset1/nested"
	echo "# Nested Direct" > "${REPO_DIR}/rulesets/ruleset1/nested/direct_nested.mdc"

	manifest_file="${TEST_DIR}/commit_index.skbd"
	printf '%s\t.cursor/rules\trules\trulesets\nrules/do-thing.md\nrules/rule3.mdc\nrulesets/ruleset1\n' \
		"${TEST_SOURCE_REPO}" > "${manifest_file}"

	assertTrue "build_commit_deploy_filename_index should return 0" \
		"build_commit_deploy_filename_index '${manifest_file}'"

	nl="
"
	wrapped="${nl}${BCDFI_FILES}${nl}"
	case "${wrapped}" in
		*"${nl}do-thing.md${nl}"*) ;;
		*) fail "BCDFI_FILES must include single-file .md command do-thing.md; got: ${BCDFI_FILES}" ;;
	esac
	case "${wrapped}" in
		*"${nl}rule3.mdc${nl}"*) ;;
		*) fail "BCDFI_FILES must include single-file rule3.mdc; got: ${BCDFI_FILES}" ;;
	esac
	case "${wrapped}" in
		*"${nl}rule1.mdc${nl}"*) ;;
		*) fail "BCDFI_FILES must include symlinked ruleset rule1.mdc; got: ${BCDFI_FILES}" ;;
	esac
	case "${wrapped}" in
		*"${nl}rule2.mdc${nl}"*) ;;
		*) fail "BCDFI_FILES must include symlinked ruleset rule2.mdc; got: ${BCDFI_FILES}" ;;
	esac
	case "${wrapped}" in
		*"${nl}direct_nested.mdc${nl}"*) ;;
		*) fail "BCDFI_FILES must include nested regular file direct_nested.mdc; got: ${BCDFI_FILES}" ;;
	esac
	return 0
}

# Verify missing/empty manifests and zero-directory manifests do not pick up unrelated $PWD *.mdc files
test_build_commit_deploy_filename_index_missing_empty_and_zero_dir_cwd_isolation() {
	assertFalse "Missing manifest should return 1" \
		"build_commit_deploy_filename_index '${TEST_DIR}/missing.skbd'"
	assertEquals "BCDFI_FILES should be empty on missing manifest" "" "${BCDFI_FILES}"

	empty_manifest="${TEST_DIR}/empty_entries.skbd"
	printf '%s\t.cursor/rules\trules\trulesets\n' "${TEST_SOURCE_REPO}" > "${empty_manifest}"

	# Place an unrelated .mdc file in $PWD to guard against unguarded 'find "$@"' scanning '.'
	echo "# Unrelated project file" > "${PWD}/cwd_unrelated.mdc"

	assertTrue "Header-only manifest should return 0" \
		"build_commit_deploy_filename_index '${empty_manifest}'"
	assertEquals "Header-only manifest must yield empty BCDFI_FILES" "" "${BCDFI_FILES}"

	single_only_manifest="${TEST_DIR}/single_only.skbd"
	printf '%s\t.cursor/rules\trules\trulesets\nrules/rule1.mdc\n' "${TEST_SOURCE_REPO}" > "${single_only_manifest}"

	assertTrue "Single-file-only manifest should return 0" \
		"build_commit_deploy_filename_index '${single_only_manifest}'"
	assertEquals "Single-file-only manifest must contain only rule1.mdc (never $PWD files)" \
		"rule1.mdc" "${BCDFI_FILES}"
}

# Verify dual-mode .md command in both commit and local manifests resolves with commit winning
test_dual_mode_command_conflict_commit_wins() {
	echo "# Do Thing Command" > "${REPO_DIR}/rules/do-thing.md"

	cmd_init "${TEST_SOURCE_REPO}" -d ".cursor/rules" --commit >/dev/null
	cmd_init "${TEST_SOURCE_REPO}" -d ".cursor/rules" --local >/dev/null

	# Manually place rules/do-thing.md in both manifests to simulate concurrent branch merge
	add_manifest_entry_to_file "${COMMIT_MANIFEST_FILE}" "rules/do-thing.md"
	add_manifest_entry_to_file "${LOCAL_MANIFEST_FILE}" "rules/do-thing.md"

	sync_all_modes

	assertFalse "Conflicting command rules/do-thing.md must be pruned from LOCAL_MANIFEST_FILE" \
		"manifest_has_entry '${LOCAL_MANIFEST_FILE}' 'rules/do-thing.md'"
	assertTrue "Command rules/do-thing.md must remain in COMMIT_MANIFEST_FILE" \
		"manifest_has_entry '${COMMIT_MANIFEST_FILE}' 'rules/do-thing.md'"
	assertTrue "Command must deploy to .cursor/commands/shared/do-thing.md" \
		"[ -f '.cursor/commands/shared/do-thing.md' ]"
	assertFalse "Command must not deploy to .cursor/commands/local/do-thing.md" \
		"[ -f '.cursor/commands/local/do-thing.md' ]"
	return 0
}

# Verify _SAM_COMMIT_FILES is refreshed across repeated sync_all_modes calls in the same shell
test_sync_all_modes_commit_index_not_stale_across_calls() {
	cmd_init "${TEST_SOURCE_REPO}" -d ".cursor/rules" --commit >/dev/null
	cmd_init "${TEST_SOURCE_REPO}" -d ".cursor/rules" --local >/dev/null

	# Commit mode has rule1.mdc; local mode has ruleset1 (containing rule1.mdc and rule2.mdc)
	cmd_add_rule "rule1.mdc" --commit >/dev/null
	cmd_add_ruleset "ruleset1" --local >/dev/null

	assertTrue "Commit rule1.mdc should be in shared" "[ -f '.cursor/rules/shared/rule1.mdc' ]"
	assertFalse "Conflicting rule1.mdc must be suppressed in local" "[ -f '.cursor/rules/local/rule1.mdc' ]"
	assertTrue "Non-conflicting rule2.mdc should be in local" "[ -f '.cursor/rules/local/rule2.mdc' ]"

	# Remove rule1.mdc from commit manifest and re-run sync_all_modes in the same shell
	remove_manifest_entry_from_file "${COMMIT_MANIFEST_FILE}" "rules/rule1.mdc"
	sync_all_modes

	assertFalse "Removed rule1.mdc must be gone from shared" "[ -f '.cursor/rules/shared/rule1.mdc' ]"
	assertTrue "Local ruleset1 rule1.mdc must redeploy once commit conflict is gone" \
		"[ -f '.cursor/rules/local/rule1.mdc' ]"
	return 0
}

# Verify direct file_exists_in_commit_mode calls outside sync_all_modes reflect manifest edits immediately
test_standalone_file_exists_in_commit_mode_fresh_outside_sync() {
	cmd_init "${TEST_SOURCE_REPO}" -d ".cursor/rules" --commit >/dev/null
	cmd_add_rule "rule1.mdc" --commit >/dev/null

	assertTrue "rule1.mdc should exist in commit mode initially" \
		"file_exists_in_commit_mode 'rule1.mdc'"

	remove_manifest_entry_from_file "${COMMIT_MANIFEST_FILE}" "rules/rule1.mdc"
	assertFalse "file_exists_in_commit_mode must reflect manifest edit immediately outside sync_all_modes" \
		"file_exists_in_commit_mode 'rule1.mdc'"
	return 0
}

# shellcheck disable=SC1090
. "$(dirname "$0")/../../../shunit2"
