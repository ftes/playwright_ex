#!/usr/bin/env bash
# The agent tasks of loop.yml: OpenCode fixes $TEST on $BROWSER in $LANE. Leaves the artifact `flake` with
# summary.md (its first line FIXED, UPSTREAM or UNCLEAR) and, unless unclear, fix.patch, as good as public. Fails without
# them or if the model's token is in them, and, after leaving them, if the fix fails its checks.
set -euo pipefail
if [[ ${1:-} == --dry-run && $# == 2 ]]; then
  exec bash "$(dirname "$0")/flake-dry-run.sh" "$2"
fi
fail() { echo "$1"; exit 1; }
# Hidden files too.
clear_artifacts() { find "${RWX_ARTIFACTS:?}" -mindepth 1 -delete; }
[[ $TEST =~ ^test/[a-z0-9_/]+_test\.exs:[0-9]+$ ]] || fail "Unexpected test"
[[ $BROWSER =~ ^(chromium|firefox|webkit)$ ]] || fail "Unexpected browser"
[[ $LANE =~ ^(newest|oldest)$ ]] || fail "Unexpected lane"
[[ $FAILURE =~ ^[A-Za-z0-9+/]+=*$ && ${#FAILURE} -le 16000 ]] || fail "Unexpected failure report"
[[ -n $CLAUDE_CODE_OAUTH_TOKEN ]] || fail "The vault has no CLAUDE_CODE_OAUTH_TOKEN"
file=${TEST%:*}
[[ -f $file ]] || fail "$file doesn't exist"
source=$(sed -n "${TEST#*:}p" "$file")
[[ $source =~ ^\ +test ]] || fail "No test at $TEST: has the file changed since it failed?"

mkdir -p /tmp/out /tmp/oc
base64 -d <<< "$FAILURE" > /tmp/failure.log
{
  cat .rwx/flake-agent.md
  echo "The test: $TEST on $BROWSER, $LANE lane, $(nproc) CPUs. It is $(date -u +%H:%M) UTC, and you have 40 minutes: write the summary by minute 35."
} > /tmp/prompt
# For a Node script on upstream's client, as in the `loop` task.
PW_CORE=$(echo ~/.cache/playwright/"$(cat DRIVER_VERSION)"/linux-*/package)
export PW_CORE
env -u CLAUDE_CODE_OAUTH_TOKEN Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp > /dev/null 2>&1 &
git init -q . && git add -A && git -c user.name=ci -c user.email=ci@localhost commit -qm base
base=$(git rev-parse HEAD)
sudo sh -c 'rm -f /etc/sudoers.d/*; sed -i "/NOPASSWD/d" /etc/sudoers'
if sudo -n true 2> /dev/null; then fail "sudo still works"; fi

# Not XDG_CACHE_HOME: it has the driver and the browsers.
export XDG_CONFIG_HOME=/tmp/oc/config XDG_DATA_HOME=/tmp/oc/data XDG_STATE_HOME=/tmp/oc/state CLAUDE_CONFIG_DIR=/tmp/oc/claude
model=claude-opus-5-5
OPENCODE_CONFIG_CONTENT=$(jq -nc --arg m "$model" '{share: "disabled", formatter: false, lsp: false, snapshots: false,
  permissions: [{action: "*", resource: "*", effect: "allow"}, {action: "webfetch", resource: "*", effect: "deny"},
    {action: "websearch", resource: "*", effect: "deny"}],
  providers: {"claude-agent": {models: {($m): {name: $m, modelID: $m}}}}}')
export OPENCODE_CONFIG_CONTENT
opencode --standalone auth login claude-agent --method claude-login < /dev/null > /dev/null 2>&1 || fail "The model login failed"
before=$(pgrep -u "$(id -u)" || true)
rc=0
timeout -k 20 40m opencode --standalone run --archived --format json --model "claude-agent/$model" \
  < /tmp/prompt > /tmp/oc/session.jsonl 2> /tmp/oc/stderr.log || rc=$?
echo "Session: exit $rc, $SECONDS s, $(grep -c '"step_finish"' /tmp/oc/session.jsonl || true) steps"
token=$CLAUDE_CODE_OAUTH_TOKEN
unset CLAUDE_CODE_OAUTH_TOKEN
rm -rf /tmp/oc
# What the session left running would disturb the checks.
after=$(pgrep -u "$(id -u)" || true)
for pid in $(comm -13 <(sort <<< "$before") <(sort <<< "$after")); do kill -KILL "$pid" 2> /dev/null || true; done
clear_artifacts

[[ -f /tmp/out/summary.md && ! -L /tmp/out/summary.md ]] || fail "The agent left no summary"
result=$(head -n 1 /tmp/out/summary.md)
[[ $result =~ ^(FIXED|UPSTREAM|UNCLEAR)$ ]] || fail "The agent left no result"
checks() {
  mix playwright.parity
  # Only text in docs/upstream-issues.md, which flake-publish.py enforces.
  if [[ $result == UPSTREAM ]]; then return; fi
  # The oldest lane has another formatter, and more warnings: ci.yml checks them on the newest only.
  if [[ $LANE == newest ]]; then mix format --check-formatted; mix compile --warnings-as-errors; mix credo; fi
  mapfile -t tests < <(git diff --cached --name-only "$base" -- 'test/*_test.exs')
  mix test "$file" "${tests[@]}"
  # The fix may have moved the test.
  line=${TEST#*:}
  if [[ $(sed -n "${line}p" "$file") != "$source" ]]; then
    line=$(grep -nxF -- "$source" "$file" | cut -d: -f1 || true)
    [[ $line =~ ^[0-9]+$ ]] || fail "The test's line is gone from $file, or there several times"
  fi
  for attempt in $(seq 20); do
    bash .rwx/attempt.sh "mix test $file:$line" || { tail -n 60 /tmp/log; fail "The test didn't pass in attempt $attempt of 20"; }
  done
}
checked=0
if [[ $result != UNCLEAR ]]; then
  git add -A
  git diff --cached --binary --full-index --no-renames "$base" > /tmp/fix.patch
  [[ -s /tmp/fix.patch ]] || fail "$result without a patch"
  # Not `checks ||`, which would turn its `set -e` off.
  set +e; (set -e; checks); checked=$?; set -e
fi

# Only these, whatever the agent or the tests put there.
clear_artifacts
mkdir "$RWX_ARTIFACTS/flake"
cat /tmp/out/summary.md > "$RWX_ARTIFACTS/flake/summary.md"
if [[ $result != UNCLEAR ]]; then cat /tmp/fix.patch > "$RWX_ARTIFACTS/flake/fix.patch"; fi
if grep -rqF -f <(printf '%s\n' "$token") "$RWX_ARTIFACTS"; then clear_artifacts; fail "The model's token is in the output: no artifact"; fi
[[ $checked == 0 ]] || fail "The fix failed its checks: see the log, and the artifact for the patch"
echo "$result"
