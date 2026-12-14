#!/bin/sh
#
# test_manifest_parsing.test.sh - Unit tests for in-shell manifest parsing helpers
#
# Verifies split_manifest_header(), manifest_has_entry(), unterminated header
# handling in read_manifest_metadata()/parse_manifest_metadata(), fresh
# re-parsing in cache_manifest_metadata(), and legacy 2-column header upgrade
# in remove_manifest_entry_from_file().
#
# Dependencies: shunit2, common test utilities
# Usage: sh tests/unit/test_manifest_parsing.test.sh

# Load common test utilities
# shellcheck disable=SC1091
. "$(dirname "$0")/../common.sh"

# Source the actual implementation from ai-rizz
source_ai_rizz

# Verify 2-column legacy header sets default rules/rulesets paths and legacy flag
test_split_manifest_header_legacy_2col() {
	header=$(printf 'https://example.com/repo.git\t.cursor')
	split_manifest_header "${header}"

	assertEquals "Source repo should match col 1" "https://example.com/repo.git" "${SMH_SOURCE_REPO}"
	assertEquals "Target dir should match col 2" ".cursor" "${SMH_TARGET_DIR}"
	assertEquals "Rules path should default to rules" "rules" "${SMH_RULES_PATH}"
	assertEquals "Rulesets path should default to rulesets" "rulesets" "${SMH_RULESETS_PATH}"
	assertEquals "Legacy 2-col flag should be true" "true" "${SMH_IS_LEGACY_2COL}"
}

# Verify 4-column header preserves internal spaces in every field
test_split_manifest_header_4col_with_spaces() {
	header=$(printf 'file:///my repo\tmy target/dir\tmy docs\tmy sets')
	split_manifest_header "${header}"

	assertEquals "Source repo should preserve space" "file:///my repo" "${SMH_SOURCE_REPO}"
	assertEquals "Target dir should preserve space" "my target/dir" "${SMH_TARGET_DIR}"
	assertEquals "Rules path should preserve space" "my docs" "${SMH_RULES_PATH}"
	assertEquals "Rulesets path should preserve space" "my sets" "${SMH_RULESETS_PATH}"
	assertEquals "Legacy 2-col flag should be false" "false" "${SMH_IS_LEGACY_2COL}"
}

# Verify consecutive tabs preserve an empty middle field without IFS tab collapse
test_split_manifest_header_consecutive_tabs() {
	header=$(printf 'repo_url\t.cursor\t\tcustom_sets')
	split_manifest_header "${header}"

	assertEquals "Source repo should match col 1" "repo_url" "${SMH_SOURCE_REPO}"
	assertEquals "Target dir should match col 2" ".cursor" "${SMH_TARGET_DIR}"
	assertEquals "Empty col 3 between adjacent tabs must stay empty" "" "${SMH_RULES_PATH}"
	assertEquals "Col 4 must not shift into col 3" "custom_sets" "${SMH_RULESETS_PATH}"
	assertEquals "Legacy 2-col flag should be false" "false" "${SMH_IS_LEGACY_2COL}"
}

# Verify 5+ column headers ignore trailing columns beyond column 4
test_split_manifest_header_5col_forward_compat() {
	header=$(printf 'repo_url\t.cursor\tdocs\tsets\tfuture_col5\tfuture_col6')
	split_manifest_header "${header}"

	assertEquals "Source repo should match col 1" "repo_url" "${SMH_SOURCE_REPO}"
	assertEquals "Target dir should match col 2" ".cursor" "${SMH_TARGET_DIR}"
	assertEquals "Rules path should match col 3" "docs" "${SMH_RULES_PATH}"
	assertEquals "Rulesets path should match col 4 without trailing cols" "sets" "${SMH_RULESETS_PATH}"
	assertEquals "Legacy 2-col flag should be false" "false" "${SMH_IS_LEGACY_2COL}"
}

# Verify manifest_has_entry matches literal entries and does not treat '.' as regex wildcard
test_manifest_has_entry_exact_and_dot_literal() {
	manifest_file="${TEST_DIR}/literal.skbd"
	printf 'repo\t.cursor\trules\trulesets\nrules/foo.mdc\nrules/bar.md\n' > "${manifest_file}"

	assertTrue "Exact entry rules/foo.mdc should match" "manifest_has_entry '${manifest_file}' 'rules/foo.mdc'"
	assertFalse "Different entry rules/fooXmdc must not match rules/foo.mdc" "manifest_has_entry '${manifest_file}' 'rules/fooXmdc'"

	# Put the non-dot character in the manifest and '.' in the query so a regex
	# lookup (grep "^${query}$") would falsely match while literal '=' rejects it.
	regex_trap_manifest="${TEST_DIR}/regex_trap.skbd"
	printf 'repo\t.cursor\trules\trulesets\nrules/fooXmdc\n' > "${regex_trap_manifest}"
	assertFalse "Query dot in rules/foo.mdc must not regex-match rules/fooXmdc" \
		"manifest_has_entry '${regex_trap_manifest}' 'rules/foo.mdc'"

	assertFalse "Missing file should return 1" "manifest_has_entry '${TEST_DIR}/does-not-exist.skbd' 'rules/foo.mdc'"
	return 0
}

# Verify manifest_has_entry ignores line 1 metadata header and blank lines
test_manifest_has_entry_skips_header_and_blank_lines() {
	manifest_file="${TEST_DIR}/header_blank.skbd"
	header=$(printf 'repo\t.cursor\trules\trulesets')
	printf '%s\n\nrules/real.mdc\n\n' "${header}" > "${manifest_file}"

	assertFalse "Header line must not match as an entry" "manifest_has_entry '${manifest_file}' '${header}'"
	assertFalse "Empty target string must not match blank lines" "manifest_has_entry '${manifest_file}' ''"
	assertTrue "Real entry after blank line should match" "manifest_has_entry '${manifest_file}' 'rules/real.mdc'"
	return 0
}

# Verify manifest_has_entry matches a final entry lacking a trailing newline
test_manifest_has_entry_unterminated_final_line() {
	manifest_file="${TEST_DIR}/unterminated_entry.skbd"
	printf 'repo\t.cursor\trules\trulesets\nrules/no-newline.mdc' > "${manifest_file}"

	assertTrue "Unterminated final entry should match" "manifest_has_entry '${manifest_file}' 'rules/no-newline.mdc'"

	entries=$(read_manifest_entries "${manifest_file}")
	assertEquals "read_manifest_entries should also return unterminated final entry" "rules/no-newline.mdc" "${entries}"
}

# Verify read_manifest_metadata and parse_manifest_metadata accept an unterminated 1-line header
test_unterminated_header_only_manifest() {
	manifest_file="${TEST_DIR}/unterminated_header.skbd"
	printf 'https://example.com/r.git\t.cursor' > "${manifest_file}"

	meta=$(read_manifest_metadata "${manifest_file}")
	expected=$(printf 'https://example.com/r.git\t.cursor')
	assertEquals "read_manifest_metadata should preserve unterminated header" "${expected}" "${meta}"

	parse_manifest_metadata "${manifest_file}" "local"
	assertEquals "SOURCE_REPO should parse from unterminated header" "https://example.com/r.git" "${SOURCE_REPO}"
	assertEquals "TARGET_DIR should parse from unterminated header" ".cursor" "${TARGET_DIR}"
	assertEquals "RULES_PATH should default to rules" "rules" "${RULES_PATH}"
	assertEquals "RULESETS_PATH should default to rulesets" "rulesets" "${RULESETS_PATH}"
}

# Verify 0-byte and tabless manifests fail validation in read_manifest_metadata and validate_manifest_format
test_empty_and_tabless_manifest_rejected() {
	empty_file="${TEST_DIR}/empty.skbd"
	tabless_file="${TEST_DIR}/tabless.skbd"
	: > "${empty_file}"
	printf 'no_tabs_here\n' > "${tabless_file}"

	assertFalse "validate_manifest_format should reject 0-byte file" "validate_manifest_format '${empty_file}' 2>/dev/null"
	assertFalse "validate_manifest_format should reject tabless file" "validate_manifest_format '${tabless_file}' 2>/dev/null"

	err_out=$( (read_manifest_metadata "${tabless_file}") 2>&1 || echo "FAILED_AS_EXPECTED" )
	echo "${err_out}" | grep -q "Invalid manifest format" || fail "Expected Invalid manifest format error, got: ${err_out}"
	echo "${err_out}" | grep -q "FAILED_AS_EXPECTED" || fail "Expected non-zero exit from read_manifest_metadata"
	return 0
}

# Verify cache_manifest_metadata re-parses modified manifest headers fresh in the same shell
test_cache_manifest_metadata_reparses_fresh_on_disk_edit() {
	COMMIT_MANIFEST_FILE="${TEST_DIR}/ai-rizz.skbd"
	LOCAL_MANIFEST_FILE="${TEST_DIR}/ai-rizz.local.skbd"
	rm -f "${COMMIT_MANIFEST_FILE}" "${HOME}/ai-rizz.skbd"

	printf 'repo_one\t.cursor_one\trules_one\tsets_one\n' > "${LOCAL_MANIFEST_FILE}"
	cache_manifest_metadata
	assertEquals "Initial SOURCE_REPO" "repo_one" "${SOURCE_REPO}"
	assertEquals "Initial TARGET_DIR" ".cursor_one" "${TARGET_DIR}"
	assertEquals "Initial RULES_PATH" "rules_one" "${RULES_PATH}"
	assertEquals "Initial RULESETS_PATH" "sets_one" "${RULESETS_PATH}"

	printf 'repo_two\t.cursor_two\trules_two\tsets_two\n' > "${LOCAL_MANIFEST_FILE}"
	cache_manifest_metadata
	assertEquals "Updated SOURCE_REPO" "repo_two" "${SOURCE_REPO}"
	assertEquals "Updated TARGET_DIR" ".cursor_two" "${TARGET_DIR}"
	assertEquals "Updated RULES_PATH" "rules_two" "${RULES_PATH}"
	assertEquals "Updated RULESETS_PATH" "sets_two" "${RULESETS_PATH}"
}

# Verify remove_manifest_entry_from_file upgrades legacy 2-col header to 4-col and removes literally
test_remove_manifest_entry_upgrades_legacy_header_and_matches_literally() {
	manifest_file="${TEST_DIR}/legacy_remove.skbd"
	printf 'legacy_repo\t.cursor\nrules/foo.mdc\nrules/fooXmdc\n' > "${manifest_file}"

	remove_manifest_entry_from_file "${manifest_file}" "rules/foo.mdc"

	first_line=""
	IFS= read -r first_line < "${manifest_file}" || [ -n "${first_line}" ] || true
	expected_header=$(printf 'legacy_repo\t.cursor\trules\trulesets')
	assertEquals "Legacy 2-col header should upgrade to 4-col on entry removal" "${expected_header}" "${first_line}"

	remaining=$(read_manifest_entries "${manifest_file}")
	assertEquals "Literal non-matching entry rules/fooXmdc must survive removal of rules/foo.mdc" "rules/fooXmdc" "${remaining}"
}

# Verify read_manifest_header_line populates RMHL_HEADER on valid manifests and
# emits the standard format error without exiting the shell on invalid manifests.
test_read_manifest_header_line_validates_without_exiting() {
	valid_file="${TEST_DIR}/rmhl_valid.skbd"
	bad_file="${TEST_DIR}/rmhl_bad.skbd"
	printf '  repo_url\t.cursor\trules\trulesets  \n' > "${valid_file}"
	printf 'corrupt_header_without_tab\n' > "${bad_file}"

	assertTrue "Valid manifest header should return 0" "read_manifest_header_line '${valid_file}'"
	expected_trimmed=$(printf 'repo_url\t.cursor\trules\trulesets')
	assertEquals "RMHL_HEADER should contain trimmed header line" "${expected_trimmed}" "${RMHL_HEADER}"

	# Run inside an isolated subshell that prints a post-call marker so an
	# accidental 'exit 1' inside read_manifest_header_line fails the marker check
	# without aborting the shunit2 runner.
	bad_err_file="${TEST_DIR}/rmhl_bad.err"
	bad_probe=$(
		probe_rc=0
		read_manifest_header_line "${bad_file}" 2>"${bad_err_file}" || probe_rc=$?
		printf 'RETURNED:%s\n' "${probe_rc}"
	)
	assertEquals "Invalid manifest header must return 1 rather than exit" "RETURNED:1" "${bad_probe}"
	bad_err=$(cat "${bad_err_file}")
	echo "${bad_err}" | grep -q "Error: Invalid manifest format in ${bad_file}: First line must be 'source_repo<tab>target_dir'" || \
		fail "Expected standard invalid format error, got: ${bad_err}"

	assertFalse "Missing manifest should return 1 silently" "read_manifest_header_line '${TEST_DIR}/missing_rmhl.skbd'"
	return 0
}

# Load and run shunit2
# shellcheck disable=SC1090
. "$(dirname "$0")/../../shunit2"
