#!/bin/sh
#
# test_list_fast_index.test.sh - Integration tests for single-pass cmd_list index & tree helpers
#
# Verifies build_mode_installed_index() symlink/alias/repo-boundary rules,
# back-to-back cmd_list freshness in a single shell, space-containing entity
# names and dotfile sort ordering in cmd_list, and _readlink_f execution
# without external expr forks.
#
# Dependencies: shunit2, common test utilities
# Usage: sh tests/integration/functions/test_list_fast_index.test.sh

# shellcheck disable=SC1091
. "$(dirname "$0")/../../common.sh"

source_ai_rizz

# Verify direct entries, root/nested ruleset symlinked rules, and symlinked embedded skills are indexed
test_build_mode_installed_index_direct_and_symlinked_rules_and_skills() {
	RULES_PATH="rules"
	RULESETS_PATH="rulesets"

	# Create standalone skill and symlink it into ruleset1/skills/
	mkdir -p "${REPO_DIR}/rules/my-skill"
	echo "# Skill" > "${REPO_DIR}/rules/my-skill/SKILL.md"
	mkdir -p "${REPO_DIR}/rulesets/ruleset1/skills"
	ln -s "../../../rules/my-skill" "${REPO_DIR}/rulesets/ruleset1/skills/my-skill"

	# Create nested symlinked rule inside ruleset1/sub/
	echo "# Sub rule" > "${REPO_DIR}/rules/nested_target.mdc"
	mkdir -p "${REPO_DIR}/rulesets/ruleset1/sub"
	ln -s "../../../rules/nested_target.mdc" "${REPO_DIR}/rulesets/ruleset1/sub/nested_target.mdc"

	# Also place a non-symlink regular file in ruleset1 (must NOT mark rules/<name> installed)
	echo "# Inline file rule" > "${REPO_DIR}/rulesets/ruleset1/inline_only.mdc"
	echo "# Catalog twin" > "${REPO_DIR}/rules/inline_only.mdc"

	manifest_file="${TEST_DIR}/mode_index.skbd"
	printf '%s\t.cursor/rules\trules\trulesets\nrules/command1.md\nrulesets/ruleset1\n' \
		"${TEST_SOURCE_REPO}" > "${manifest_file}"

	build_mode_installed_index "${manifest_file}" "${REPO_DIR}"

	nl="
"
	wrapped="${nl}${BMII_ITEMS}${nl}"
	case "${wrapped}" in
		*"${nl}rules/command1.md${nl}"*) ;;
		*) fail "Direct entry rules/command1.md must be in BMII_ITEMS; got: ${BMII_ITEMS}" ;;
	esac
	case "${wrapped}" in
		*"${nl}rulesets/ruleset1${nl}"*) ;;
		*) fail "Direct ruleset entry rulesets/ruleset1 must be in BMII_ITEMS; got: ${BMII_ITEMS}" ;;
	esac
	case "${wrapped}" in
		*"${nl}rules/rule1.mdc${nl}"*) ;;
		*) fail "Root symlinked rule rules/rule1.mdc must be in BMII_ITEMS; got: ${BMII_ITEMS}" ;;
	esac
	case "${wrapped}" in
		*"${nl}rules/nested_target.mdc${nl}"*) ;;
		*) fail "Nested symlinked rule rules/nested_target.mdc must be in BMII_ITEMS; got: ${BMII_ITEMS}" ;;
	esac
	case "${wrapped}" in
		*"${nl}rules/my-skill${nl}"*) ;;
		*) fail "Symlinked embedded skill rules/my-skill must be in BMII_ITEMS; got: ${BMII_ITEMS}" ;;
	esac
	case "${wrapped}" in
		*"${nl}rules/inline_only.mdc${nl}"*)
			fail "Non-symlink regular file in ruleset must NOT mark rules/inline_only.mdc installed"
			;;
	esac
	return 0
}

# Verify aliased symlinks, out-of-repo symlinks, and zero-ruleset $PWD files are excluded from index
test_build_mode_installed_index_excludes_aliased_and_out_of_repo_symlinks() {
	# Globals read by build_mode_installed_index inside sourced ai-rizz
	# shellcheck disable=SC2034
	RULES_PATH="rules"
	# shellcheck disable=SC2034
	RULESETS_PATH="rulesets"

	echo "# Foo" > "${REPO_DIR}/rules/foo.mdc"
	mkdir -p "${REPO_DIR}/rulesets/alias_set"
	# Aliased basename: alias.mdc -> ../../rules/foo.mdc (basenames differ)
	ln -s "../../rules/foo.mdc" "${REPO_DIR}/rulesets/alias_set/alias.mdc"

	# Out-of-repo symlink with matching basename
	outside_dir="${TEST_DIR}/outside_repo"
	mkdir -p "${outside_dir}/rules"
	echo "# Outside" > "${outside_dir}/rules/evil.mdc"
	echo "# Inside evil" > "${REPO_DIR}/rules/evil.mdc"
	ln -s "${outside_dir}/rules/evil.mdc" "${REPO_DIR}/rulesets/alias_set/evil.mdc"

	manifest_file="${TEST_DIR}/alias_index.skbd"
	printf '%s\t.cursor/rules\trules\trulesets\nrulesets/alias_set\n' \
		"${TEST_SOURCE_REPO}" > "${manifest_file}"

	build_mode_installed_index "${manifest_file}" "${REPO_DIR}"

	nl="
"
	wrapped="${nl}${BMII_ITEMS}${nl}"
	case "${wrapped}" in
		*"${nl}rules/foo.mdc${nl}"*)
			fail "Aliased symlink alias.mdc -> foo.mdc must NOT mark rules/foo.mdc installed"
			;;
	esac
	case "${wrapped}" in
		*"${nl}rules/evil.mdc${nl}"*)
			fail "Out-of-repo symlink must NOT mark rules/evil.mdc installed"
			;;
	esac

	# Zero-ruleset manifest run from a directory containing a symlink into REPO_DIR
	ln -s "${REPO_DIR}/rules/rule3.mdc" "${PWD}/rule3.mdc"
	noruleset_manifest="${TEST_DIR}/noruleset.skbd"
	printf '%s\t.cursor/rules\trules\trulesets\nrules/rule1.mdc\n' \
		"${TEST_SOURCE_REPO}" > "${noruleset_manifest}"

	build_mode_installed_index "${noruleset_manifest}" "${REPO_DIR}"
	assertEquals "Zero-ruleset manifest must not scan $PWD symlinks" "rules/rule1.mdc" "${BMII_ITEMS}"
	return 0
}

# Verify repeated cmd_list calls in one shell reflect manifest edits and glyph precedence immediately
test_cmd_list_fresh_after_manifest_mutations_in_same_shell() {
	cmd_init "${TEST_SOURCE_REPO}" -d "${TEST_TARGET_DIR}" --local >/dev/null
	cmd_init "${TEST_SOURCE_REPO}" -d "${TEST_TARGET_DIR}" --commit >/dev/null
	cmd_init "${TEST_SOURCE_REPO}" -d ".cursor/rules" --global >/dev/null

	# Invoke cmd_list directly in the current shell (redirecting to a file rather
	# than $(cmd_list ...)) so shell-level globals persist across calls and any
	# stale in-memory index bug is exposed.
	list_out_file="${TEST_DIR}/cmd_list_fresh.out"

	cmd_add_rule "rule1.mdc" --global >/dev/null
	cmd_list --all > "${list_out_file}"
	out1=$(cat "${list_out_file}")
	echo "${out1}" | grep -q "  ${GLOBAL_GLYPH} rule1.mdc" || \
		fail "Expected global glyph on rule1.mdc; got: ${out1}"

	# Override in local mode (local > global)
	add_manifest_entry_to_file "${LOCAL_MANIFEST_FILE}" "rules/rule1.mdc"
	cmd_list --all > "${list_out_file}"
	out2=$(cat "${list_out_file}")
	echo "${out2}" | grep -q "  ${LOCAL_GLYPH} rule1.mdc" || \
		fail "Expected local glyph on rule1.mdc after local manifest edit; got: ${out2}"

	# Override in commit mode (commit > local > global)
	add_manifest_entry_to_file "${COMMIT_MANIFEST_FILE}" "rules/rule1.mdc"
	cmd_list --all > "${list_out_file}"
	out3=$(cat "${list_out_file}")
	echo "${out3}" | grep -q "  ${COMMITTED_GLYPH} rule1.mdc" || \
		fail "Expected committed glyph on rule1.mdc after commit manifest edit; got: ${out3}"

	# Remove from commit mode -> falls back to local immediately
	remove_manifest_entry_from_file "${COMMIT_MANIFEST_FILE}" "rules/rule1.mdc"
	cmd_list --all > "${list_out_file}"
	out4=$(cat "${list_out_file}")
	echo "${out4}" | grep -q "  ${LOCAL_GLYPH} rule1.mdc" || \
		fail "Expected fallback to local glyph on rule1.mdc after commit removal; got: ${out4}"
	return 0
}

# Verify spaces in rule/command/skill/ruleset names and dotfile LC_ALL=C ordering in ruleset trees
test_cmd_list_preserves_spaces_and_dotfile_sort_order() {
	cmd_init "${TEST_SOURCE_REPO}" -d "${TEST_TARGET_DIR}" --local >/dev/null

	echo "# Space Rule" > "${REPO_DIR}/rules/spaced rule.mdc"
	echo "# Space Cmd" > "${REPO_DIR}/rules/spaced cmd.md"
	mkdir -p "${REPO_DIR}/rules/spaced skill"
	echo "# Space Skill" > "${REPO_DIR}/rules/spaced skill/SKILL.md"
	mkdir -p "${REPO_DIR}/rulesets/spaced set"
	echo "# Plus" > "${REPO_DIR}/rulesets/spaced set/+plus.mdc"
	echo "# Dash" > "${REPO_DIR}/rulesets/spaced set/-dash.mdc"
	echo "# Hidden" > "${REPO_DIR}/rulesets/spaced set/.hid.mdc"
	echo "# Alpha" > "${REPO_DIR}/rulesets/spaced set/alpha.mdc"

	add_manifest_entry_to_file "${LOCAL_MANIFEST_FILE}" "rules/spaced rule.mdc"
	add_manifest_entry_to_file "${LOCAL_MANIFEST_FILE}" "rulesets/spaced set"

	list_out=$(cmd_list --all)

	echo "${list_out}" | grep -q "  ${LOCAL_GLYPH} spaced rule.mdc" || \
		fail "Spaced rule should render intact with local glyph; got: ${list_out}"
	echo "${list_out}" | grep -q "  ${UNINSTALLED_GLYPH} /spaced cmd" || \
		fail "Spaced command should render intact; got: ${list_out}"
	echo "${list_out}" | grep -q "  ${UNINSTALLED_GLYPH} spaced skill/" || \
		fail "Spaced skill should render intact; got: ${list_out}"
	echo "${list_out}" | grep -q "  ${LOCAL_GLYPH} spaced set" || \
		fail "Spaced ruleset should render intact with local glyph; got: ${list_out}"

	# Verify exact LC_ALL=C sort order inside 'spaced set': +plus.mdc, -dash.mdc, .hid.mdc, alpha.mdc
	expected_tree="    ├── +plus.mdc
    ├── -dash.mdc
    ├── .hid.mdc
    └── alpha.mdc"
	case "${list_out}" in
		*"${expected_tree}"*) ;;
		*) fail "Expected LC_ALL=C sorted tree (+plus, -dash, .hid, alpha); got: ${list_out}" ;;
	esac
	return 0
}

# Deliberate performance guard: _readlink_f must resolve symlink chains without external expr on PATH
test_readlink_f_resolves_nested_symlinks_without_expr() {
	chain_dir="${TEST_DIR}/rlf_chain"
	mkdir -p "${chain_dir}/real_dir/nested"
	echo "payload" > "${chain_dir}/real_dir/nested/target.txt"
	ln -s "real_dir/nested/target.txt" "${chain_dir}/hop1"
	ln -s "${chain_dir}/hop1" "${chain_dir}/hop2"

	expected_dir=$(cd -P "${chain_dir}/real_dir/nested" && pwd)
	expected_path="${expected_dir}/target.txt"

	# Restrict PATH to a stub bin containing only ls (omitting expr)
	stub_bin="${TEST_DIR}/stub_bin_rlf"
	mkdir -p "${stub_bin}"
	ls_bin=$(command -v ls)
	ln -s "${ls_bin}" "${stub_bin}/ls"

	orig_path="${PATH}"
	PATH="${stub_bin}"
	export PATH
	rlf_rc=0
	rlf_out=$(_readlink_f "${chain_dir}/hop2" 2>&1) || rlf_rc=$?
	PATH="${orig_path}"
	export PATH

	assertEquals "_readlink_f must return 0 without expr on PATH" "0" "${rlf_rc}"
	assertEquals "_readlink_f must resolve target without expr on PATH" "${expected_path}" "${rlf_out}"
}

# shellcheck disable=SC1090
. "$(dirname "$0")/../../../shunit2"
