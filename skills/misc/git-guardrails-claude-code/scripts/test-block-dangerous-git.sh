#!/bin/bash

set -u

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HOOK="$SCRIPT_DIR/block-dangerous-git.sh"
TEMP_DIR=$(mktemp -d)
trap 'rm -rf "$TEMP_DIR"' EXIT

mkdir "$TEMP_DIR/bin" "$TEMP_DIR/no-jq"
cat >"$TEMP_DIR/bin/jq" <<'EOF'
#!/bin/bash
cat >/dev/null
[[ "${TEST_JQ_FAIL:-}" != 1 ]] || exit 4
printf '%s\n' "${TEST_COMMAND:-}"
EOF
chmod +x "$TEMP_DIR/bin/jq"

failures=0

assert_status() {
  local expected="$1"
  local command="$2"
  local actual

  TEST_COMMAND="$command" PATH="$TEMP_DIR/bin:$PATH" "$HOOK" <<<'{}' >/dev/null 2>&1
  actual=$?

  if [[ "$actual" -ne "$expected" ]]; then
    echo "FAIL: expected status $expected, got $actual: $command" >&2
    ((failures++))
  fi
}

assert_status 2 "git push origin main"
assert_status 2 "git -C /tmp push origin main"
assert_status 2 "git -C '/tmp/a path' push origin main"
assert_status 2 "git -c advice.detachedHead=false push origin main"
assert_status 2 "/usr/bin/git --no-pager push origin main"
assert_status 2 "git -P push origin main"
assert_status 2 "GIT_DIR=/tmp/repo git push origin main"
assert_status 2 "command git push origin main"
assert_status 2 "sudo git push origin main"
assert_status 2 "env git push origin main"
assert_status 2 "git branch --delete --force doomed"
assert_status 2 "git branch -d -f doomed"
assert_status 2 "git clean -d -f"
assert_status 2 "git clean -df"
assert_status 2 "git reset --hard HEAD~1"
assert_status 2 "git checkout -- ."
assert_status 2 "cd repo && git restore ."
assert_status 2 "bash -c 'git push origin main'"
assert_status 2 "bash -lc 'cd repo && git clean -f'"
assert_status 2 'bash -c "bash -c '\''git push origin main'\''"'
assert_status 2 "echo \$(git push origin main)"
assert_status 2 "echo \`git push origin main\`"

assert_status 0 "git status"
assert_status 0 "git clean -n"
assert_status 0 "git branch -d merged-branch"
assert_status 0 "git reset --soft HEAD~1"
assert_status 0 "git checkout main"
assert_status 0 "git --help push"
assert_status 0 "git --exec-path push"
assert_status 0 "git --exec-path=/tmp push"

TEST_JQ_FAIL=1 TEST_COMMAND="git status" PATH="$TEMP_DIR/bin:$PATH" "$HOOK" <<<'not json' >/dev/null 2>&1
if [[ "$?" -ne 2 ]]; then
  echo "FAIL: malformed hook input was not blocked" >&2
  ((failures++))
fi

PATH="$TEMP_DIR/no-jq" "$HOOK" <<<'{}' >/dev/null 2>&1
if [[ "$?" -ne 2 ]]; then
  echo "FAIL: missing jq was not blocked" >&2
  ((failures++))
fi

if ((failures > 0)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi

echo "All git guardrail tests passed"
