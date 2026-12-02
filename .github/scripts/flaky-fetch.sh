#!/usr/bin/env bash
# Fetches our flaky tests' counts and CI runs of the last 7 days from RWX into $1, and last week's
# ranking. Only the suites .rwx/ci.yml defines: experiments upload to others.
set -euo pipefail
out=$1
api=https://cloud.rwx.com/captain/api/test_suites
captain() { curl -fsS --retry 3 --max-time 60 -H @- "$1" <<< "Authorization: Bearer $RWX_ACCESS_TOKEN"; }

mkdir -p "$out/counts" "$out/previous"
captain "$api" > "$out/suites.json"
for suite in $(sed -nE 's/.*\{.*CAPTAIN_SUITE_ID: ([A-Za-z0-9_-]+),.*/\1/p' .rwx/ci.yml); do
  if jq -e --arg id "$suite" 'any(.test_suites[]; .identifier == $id)' "$out/suites.json" > /dev/null; then
    captain "$api/flaky_tests?test_suite_identifier=$suite" > "$out/counts/$suite.json"
  else
    echo "::notice::Captain has no suite $suite yet."
  fi
done

since=$(jq -nr 'now - 7 * 86400 | todate')
cursor=() pages=()
for page in $(seq 10); do
  rwx runs list --repository playwright_ex --definition .rwx/ci.yml --limit 100 --json "${cursor[@]}" > "$out/runs-$page.json"
  pages+=("$out/runs-$page.json")
  next=$(jq -r '.Pagination.NextCursor // ""' "$out/runs-$page.json")
  if [[ -z $next ]] || jq -e --arg since "$since" '.Runs | length == 0 or last.CreatedAt < $since' "$out/runs-$page.json" > /dev/null; then break; fi
  cursor=(--cursor "$next")
done
jq -s --arg since "$since" '[.[].Runs[] | select(.CreatedAt >= $since)]' "${pages[@]}" > "$out/runs.json"

# Any workflow run can name an artifact so, a fork's PR too: only this repo's default branch.
id=$(gh api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=flaky-ranking&per_page=100" | jq -r --arg since "$since" '
  [.artifacts[] | select(.expired | not) | select(.created_at <= $since and .workflow_run.head_branch == "main"
    and .workflow_run.head_repository_id == .workflow_run.repository_id)] | max_by(.created_at).id // ""')
if [[ -n $id ]]; then
  gh api "repos/$GITHUB_REPOSITORY/actions/artifacts/$id/zip" > "$out/previous.zip"
  unzip -q -o "$out/previous.zip" ranking.json -d "$out/previous"
fi
