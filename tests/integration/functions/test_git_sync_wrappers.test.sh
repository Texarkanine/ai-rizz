#!/bin/sh
#
# test_git_sync_wrappers.test.sh - Integration tests for git cache wrapper helpers
#
# Verifies get_repo_dir(), git_sync(), and sync_global_repo() avoid external
# basename/dirname/mkdir forks on warm caches, create parent directories on
# initial clone, and preserve upstream auto-pull on cmd_list.
#
# Dependencies: shunit2, common test utilities
# Usage: sh tests/integration/functions/test_git_sync_wrappers.test.sh

# shellcheck disable=SC1091
. "$(dirname "$0")/../../common.sh"

source_ai_rizz
# Re-source real ai-rizz functions over common.sh's git_sync/sync_global_repo mocks
# shellcheck disable=SC1090
. "${AI_RIZZ_PATH}"

# Deliberate performance guard: get_repo_dir must not fork external basename
# in either git-repo or non-git directories when PATH contains only git.
test_get_repo_dir_zero_basename_forks() {
	stub_bin="${TEST_DIR}/stub_bin"
	mkdir -p "${stub_bin}"
	git_bin=$(command -v git)
	ln -s "${git_bin}" "${stub_bin}/git"

	init_global_paths

	# 1. Inside a git repository (APP_DIR from setUp)
	orig_path="${PATH}"
	PATH="${stub_bin}"
	export PATH
	git_repo_result=$(get_repo_dir 2>/dev/null || echo "FAILED_GIT_DIR")
	PATH="${orig_path}"
	export PATH

	assertEquals "get_repo_dir inside git repo should resolve without basename" \
		"${CONFIG_DIR}/repos/app/repo" "${git_repo_result}"

	# 2. Outside any git repository
	nogit_dir="${TEST_DIR}/plain_dir"
	mkdir -p "${nogit_dir}"
	cd "${nogit_dir}" || fail "Failed to cd to nogit_dir"

	orig_path="${PATH}"
	PATH="${stub_bin}"
	export PATH
	nogit_result=$(get_repo_dir 2>/dev/null || echo "FAILED_NOGIT_DIR")
	PATH="${orig_path}"
	export PATH

	assertEquals "get_repo_dir outside git repo should resolve without basename" \
		"${CONFIG_DIR}/repos/plain_dir/repo" "${nogit_result}"
}

# Deliberate performance guard: warm-cache git_sync and sync_global_repo must
# pull without forking external dirname or mkdir when cache dirs already exist.
test_warm_git_sync_and_sync_global_repo_zero_dirname_mkdir_forks() {
	init_global_paths
	upstream_url="file://${TEST_DIR}/${TEST_SOURCE_REPO}"

	REPO_DIR="${CONFIG_DIR}/repos/app/repo"
	GLOBAL_REPO_DIR="${CONFIG_DIR}/repos/_ai-rizz.global/repo"

	# Populate warm caches first with normal PATH
	assertTrue "Initial cold git_sync should succeed" "git_sync '${upstream_url}'"
	printf '%s\t.cursor/rules\trules\trulesets\n' "${upstream_url}" > "${GLOBAL_MANIFEST_FILE}"
	assertTrue "Initial cold sync_global_repo should succeed" "sync_global_repo"

	# Build restricted PATH containing only git (omitting dirname and mkdir)
	stub_bin="${TEST_DIR}/stub_bin_sync"
	mkdir -p "${stub_bin}"
	git_bin=$(command -v git)
	ln -s "${git_bin}" "${stub_bin}/git"

	orig_path="${PATH}"
	PATH="${stub_bin}"
	export PATH
	gs_rc=0
	gs_err=$(git_sync "${upstream_url}" 2>&1) || gs_rc=$?
	sgr_rc=0
	sgr_err=$(sync_global_repo 2>&1) || sgr_rc=$?
	PATH="${orig_path}"
	export PATH

	assertEquals "Warm git_sync must succeed without dirname/mkdir on PATH" "0" "${gs_rc}"
	assertEquals "Warm git_sync must not emit command-not-found errors" "" "${gs_err}"
	assertEquals "Warm sync_global_repo must succeed without dirname/mkdir on PATH" "0" "${sgr_rc}"
	assertEquals "Warm sync_global_repo must not emit command-not-found errors" "" "${sgr_err}"
}

# Verify cold-cache git_sync and sync_global_repo create missing parent dirs and clone
test_cold_git_sync_and_sync_global_repo_create_parent_dirs() {
	init_global_paths
	upstream_url="file://${TEST_DIR}/${TEST_SOURCE_REPO}"

	REPO_DIR="${TEST_DIR}/deep/missing/project/repo"
	GLOBAL_REPO_DIR="${TEST_DIR}/deep/missing/global/repo"
	printf '%s\t.cursor/rules\trules\trulesets\n' "${upstream_url}" > "${GLOBAL_MANIFEST_FILE}"

	assertTrue "Cold git_sync should create parent dirs and clone" "git_sync '${upstream_url}'"
	assertTrue "Project cache rule1.mdc should exist" "[ -f '${REPO_DIR}/rules/rule1.mdc' ]"

	assertTrue "Cold sync_global_repo should create parent dirs and clone" "sync_global_repo"
	assertTrue "Global cache rule1.mdc should exist" "[ -f '${GLOBAL_REPO_DIR}/rules/rule1.mdc' ]"
}

# Verify cmd_list --all auto-pulls newly committed upstream rules into warm cache
test_cmd_list_autopulls_new_upstream_commit() {
	init_global_paths
	upstream_dir="${TEST_DIR}/${TEST_SOURCE_REPO}"
	upstream_url="file://${upstream_dir}"

	REPO_DIR=$(get_repo_dir)
	cmd_init "${upstream_url}" -d "${TEST_TARGET_DIR}" --local >/dev/null

	# Commit a brand-new rule to upstream after init
	echo "# Fresh Upstream Rule" > "${upstream_dir}/rules/brand_new_upstream.mdc"
	git -C "${upstream_dir}" add rules/brand_new_upstream.mdc >/dev/null 2>&1
	git -C "${upstream_dir}" commit --no-gpg-sign -m "Add brand_new_upstream" >/dev/null 2>&1

	list_out=$(cmd_list --all)
	echo "${list_out}" | grep -q "brand_new_upstream" || \
		fail "cmd_list --all must auto-pull and display newly committed upstream rule"
	return 0
}

# shellcheck disable=SC1090
. "$(dirname "$0")/../../../shunit2"
