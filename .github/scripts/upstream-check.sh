#!/usr/bin/env bash
# Emit a version only when a new, unhandled stable release is eligible.
set -euo pipefail
repo=${GITHUB_REPOSITORY:-ftes/playwright_ex}
from=$(cat "$(dirname "$0")/../../DRIVER_VERSION")
target=${1:-$(curl -fsSL --retry 3 https://registry.npmjs.org/playwright-core/latest | jq -er .version)}
stable='^[0-9]+\.[0-9]+\.[0-9]+$'
[[ $target =~ $stable && $from =~ $stable ]] || { echo "Expected stable X.Y.Z versions" >&2; exit 1; }
if [[ $from == "$target" || $(printf '%s\n%s\n' "$from" "$target" | sort -V | tail -1) != "$target" ]]; then
  echo "No update: pinned $from, selected $target."
  exit 0
fi
# npm sometimes publishes before the upstream tag. Wait for the next scheduled check.
tag="refs/tags/v$target"
refs=$(gh api "repos/microsoft/playwright/git/matching-refs/tags/v$target" --jq '.[].ref')
if ! grep -Fxq "$tag" <<< "$refs"; then
  echo "Waiting for $tag."
  exit 0
fi
# Respect releases handled by either generation of the updater, including closed PRs.
for branch in "upstream/$target" "upstream-pilot/$target"; do
  prs=$(gh api --method GET "repos/$repo/pulls" -f state=all -f head="${repo%%/*}:$branch" --jq '.[].html_url')
  refs=$(gh api "repos/$repo/git/matching-refs/heads/$branch" --jq '.[].ref')
  if [[ -n $prs ]] || grep -Fxq "refs/heads/$branch" <<< "$refs"; then
    echo "Already handled: $branch"
    exit 0
  fi
done
printf 'version=%s\n' "$target" | tee -a "${GITHUB_OUTPUT:-/dev/null}"
