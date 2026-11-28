#!/usr/bin/env bash
# Tests for resolve-version.sh. Run: bash .github/scripts/resolve-version_test.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="${here}/resolve-version.sh"
pass=0
fail=0

# A stub `gh` stands in for the default branch: it logs its arguments and
# prints a workflow file whose LATEST_VERSION line is $FAKE_LATEST_LINE (a
# release reads that value with `gh api`). FAKE_GH_FAIL=1 makes it fail.
stubdir="$(mktemp -d)"
trap 'rm -rf "$stubdir"' EXIT
cat >"${stubdir}/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_CALLS"
[ -n "${FAKE_GH_FAIL:-}" ] && exit 1
printf 'env:\n  IMAGE_NAME: x\n%s\n  IS_RELEASE: y\n' "$FAKE_LATEST_LINE"
STUB
chmod +x "${stubdir}/gh"
export GH_CALLS="${stubdir}/calls"

# What the default branch says is newest; tests override these.
default_latest=23
latest_line=""
gh_fail=""

# run EVENT_NAME REF_TYPE REF_NAME INPUT_VERSION -> sets $out, $err, $rc and
# $gh_calls (the stub's argument log, empty if gh was never called)
run() {
  local errfile
  errfile="$(mktemp)"
  : >"$GH_CALLS"
  out="$(EVENT_NAME="$1" REF_TYPE="$2" REF_NAME="$3" INPUT_VERSION="$4" \
    GITHUB_REPOSITORY=sakiladb/oracle DEFAULT_BRANCH=master \
    FAKE_LATEST_LINE="${latest_line:-  LATEST_VERSION: \"${default_latest}\"}" FAKE_GH_FAIL="$gh_fail" \
    PATH="${stubdir}:${PATH}" bash "$script" 2>"$errfile")"
  rc=$?
  err="$(cat "$errfile")"
  gh_calls="$(cat "$GH_CALLS")"
  rm -f "$errfile"
}

get() { printf '%s\n' "$out" | sed -n "s/^$1=//p"; }

expect() {
  local desc="$1" want="$2" got="$3"
  if [ "$got" = "$want" ]; then
    pass=$((pass + 1))
  else
    echo "FAIL: ${desc}: want '${want}', got '${got}'"
    fail=$((fail + 1))
  fi
}

# matrix entries as "version platform runner" lines, sorted
entries() {
  get matrix | jq -r '.include[] | "\(.version) \(.platform) \(.runner)"' | sort | paste -sd';' -
}

run push tag v21.0.0 ""
expect "v21.0.0 exit" 0 "$rc"
expect "v21.0.0 version" 21 "$(get version)"
expect "v21.0.0 is_latest" false "$(get is_latest)"
expect "v21.0.0 matrix" "21 linux/amd64 ubuntu-latest" "$(entries)"

run push tag v23.0.8 ""
expect "v23.0.8 exit" 0 "$rc"
expect "v23.0.8 version" 23 "$(get version)"
expect "v23.0.8 is_latest" true "$(get is_latest)"
expect "v23.0.8 matrix" "23 linux/amd64 ubuntu-latest;23 linux/arm64 ubuntu-24.04-arm" "$(entries)"

run push branch master ""
expect "master exit" 0 "$rc"
expect "master version" "" "$(get version)"
expect "master is_latest" false "$(get is_latest)"
expect "master matrix" "21 linux/amd64 ubuntu-latest;23 linux/amd64 ubuntu-latest;23 linux/arm64 ubuntu-24.04-arm" "$(entries)"

run workflow_dispatch branch master 21
expect "input 21 exit" 0 "$rc"
expect "input 21 version" 21 "$(get version)"
expect "input 21 matrix" "21 linux/amd64 ubuntu-latest" "$(entries)"

run push tag v22.0.0 ""
expect "v22.0.0 rejected" 1 "$rc"
run workflow_dispatch branch master 22
expect "input 22 rejected" 1 "$rc"
run workflow_dispatch branch master "21;rm -rf /"
expect "input with shell metachars rejected" 1 "$rc"
expect "rejection prints ::error::" "yes" "$(case "$err" in *::error::*) echo yes ;; *) echo no ;; esac)"

# A manual run started on a tag ref is not a tag push: blank input = all versions.
run workflow_dispatch tag v21.0.0 ""
expect "dispatch on tag, blank input, exit" 0 "$rc"
expect "dispatch on tag, blank input, version" "" "$(get version)"
expect "dispatch on tag, blank input, is_latest" false "$(get is_latest)"
expect "dispatch on tag, blank input, matrix" "21 linux/amd64 ubuntu-latest;23 linux/amd64 ubuntu-latest;23 linux/arm64 ubuntu-24.04-arm" "$(entries)"
run workflow_dispatch tag v21.0.0 23
expect "dispatch on tag, input 23, version" 23 "$(get version)"
# A pull_request event never resolves a tag, even with tag-like input refs.
run pull_request branch 13/merge ""
expect "pull_request matrix" "21 linux/amd64 ubuntu-latest;23 linux/amd64 ubuntu-latest;23 linux/arm64 ubuntu-24.04-arm" "$(entries)"

# --- latest is decided from the default branch, on a release only ---

# The release asks the default branch, not the checked-out commit.
run push tag v23.0.8 ""
expect "release reads the workflow from the default branch" \
  "api repos/sakiladb/oracle/contents/.github/workflows/docker-publish.yml?ref=master -H Accept: application/vnd.github.raw" \
  "$gh_calls"

# A release ignores the manual input: the version always comes from the tag.
run push tag v21.0.0 23
expect "release ignores input, exit" 0 "$rc"
expect "release ignores input, version" 21 "$(get version)"
expect "release ignores input, is_latest" false "$(get is_latest)"
expect "release ignores input, matrix" "21 linux/amd64 ubuntu-latest" "$(entries)"

# Only a release can be latest, and only a release asks the default branch.
run workflow_dispatch tag v23.0.8 23
expect "dispatch on newest tag, input 23, version" 23 "$(get version)"
expect "dispatch on newest tag, input 23, is_latest" false "$(get is_latest)"
expect "dispatch never calls gh" "" "$gh_calls"
run workflow_dispatch branch master 23
expect "dispatch on master, input 23, is_latest" false "$(get is_latest)"
run push branch master ""
expect "branch push never calls gh" "" "$gh_calls"
run pull_request branch 13/merge ""
expect "pull_request is_latest" false "$(get is_latest)"
expect "pull_request never calls gh" "" "$gh_calls"

# The default branch has moved on to a newer version than this commit knows
# about (say 24): re-releasing 23 from here must not take latest back.
default_latest=24
run push tag v23.0.9 ""
expect "default branch says 24, v23 exit" 0 "$rc"
expect "default branch says 24, v23 is_latest" false "$(get is_latest)"
run push tag v21.0.1 ""
expect "default branch says 24, v21 is_latest" false "$(get is_latest)"

# Only the version the default branch names gets latest, whichever it is.
default_latest=21
run push tag v21.0.1 ""
expect "default branch says 21, v21 is_latest" true "$(get is_latest)"
run push tag v23.0.9 ""
expect "default branch says 21, v23 is_latest" false "$(get is_latest)"
default_latest=23

# A release fails if the default branch's value can't be read.
gh_fail=1
run push tag v23.0.8 ""
expect "gh failure fails the release" 1 "$rc"
expect "gh failure prints ::error::" "yes" "$(case "$err" in *"::error::could not read LATEST_VERSION"*) echo yes ;; *) echo no ;; esac)"
expect "gh failure emits no is_latest" "" "$(get is_latest)"
gh_fail=""
latest_line="  SOMETHING_ELSE: \"23\""
run push tag v23.0.8 ""
expect "missing LATEST_VERSION fails the release" 1 "$rc"
latest_line="  LATEST_VERSION: \"\""
run push tag v23.0.8 ""
expect "empty LATEST_VERSION fails the release" 1 "$rc"
latest_line="  LATEST_VERSION: \"twenty-three\""
run push tag v23.0.8 ""
expect "non-numeric LATEST_VERSION fails the release" 1 "$rc"
latest_line=""
# A build-only run doesn't need the default branch at all.
gh_fail=1
run push branch master ""
expect "branch push with gh down, exit" 0 "$rc"
run workflow_dispatch tag v21.0.0 21
expect "dispatch with gh down, exit" 0 "$rc"
gh_fail=""

echo "resolve-version_test: ${pass} passed, ${fail} failed"
[ "$fail" -eq 0 ]
