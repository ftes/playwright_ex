#!/usr/bin/env bash
# The agent tasks of loop.yml: OpenCode fixes $TEST on $BROWSER in $LANE. Leaves the artifact `flake` with
# summary.md (its first line FIXED or UNCLEAR) and, if fixed, fix.patch. Fails without them, if the fix
# fails its checks, or if the model's token is in them: they are as good as public.
set -euo pipefail
fail() { echo "$1"; exit 1; }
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
mix playwright.upstream
env -u CLAUDE_CODE_OAUTH_TOKEN Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp > /dev/null 2>&1 &
xvfb=$!
# git/clone drops .git.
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
rc=0
timeout -k 20 40m opencode --standalone run --archived --format json --model "claude-agent/$model" \
  < /tmp/prompt > /tmp/oc/session.jsonl 2> /tmp/oc/stderr.log || rc=$?
echo "Session: exit $rc, $SECONDS s, $(grep -c '"step_finish"' /tmp/oc/session.jsonl || true) steps"
token=$CLAUDE_CODE_OAUTH_TOKEN
unset CLAUDE_CODE_OAUTH_TOKEN
rm -rf /tmp/oc

result=$(head -n 1 /tmp/out/summary.md 2> /dev/null || true)
[[ $result == FIXED || $result == UNCLEAR ]] || fail "The agent left no result"
if [[ $result == FIXED ]]; then
  git add -A
  git diff --cached --binary --full-index --no-renames "$base" > /tmp/out/fix.patch
  [[ -s /tmp/out/fix.patch ]] || fail "FIXED without a patch"
  # The oldest lane has another formatter, and more warnings: ci.yml checks them on the newest only.
  if [[ $LANE == newest ]]; then mix format --check-formatted; mix compile --warnings-as-errors; mix credo; fi
  mix playwright.parity
  mapfile -t tests < <(git diff --cached --name-only "$base" -- 'test/*_test.exs')
  mix test "$file" "${tests[@]}"
  # The fix may have moved the test.
  line=$(grep -nxF -m 1 -- "$source" "$file" | cut -d: -f1)
  for attempt in $(seq 20); do
    bash .rwx/attempt.sh "mix test $file:$line" || { tail -n 60 /tmp/log; fail "The test didn't pass in attempt $attempt of 20"; }
  done
fi
kill "$xvfb"

# In plain text and base64, at each of its three alignments.
{
  printf '%s\n%s\n' "$token" "${token: -24}"
  for pad in "" x xx; do printf '%s' "$pad$token" | base64 -w0 | cut -c5-60; done
} > /tmp/needles
if grep -rqF -f /tmp/needles /tmp/out; then fail "The model's token is in the output: no artifact"; fi
rm /tmp/needles
mkdir -p "$RWX_ARTIFACTS/flake"
cp /tmp/out/summary.md "$RWX_ARTIFACTS/flake/"
if [[ $result == FIXED ]]; then cp /tmp/out/fix.patch "$RWX_ARTIFACTS/flake/"; fi
echo "$result"
