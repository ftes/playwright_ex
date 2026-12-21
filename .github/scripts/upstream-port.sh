#!/usr/bin/env bash
# Run only in the unprivileged preparation and verification jobs.
set -euo pipefail

upstream=https://github.com/microsoft/playwright.git
stable='^[0-9]+\.[0-9]+\.[0-9]+$'
commit='^[0-9a-f]{40}$'
export PW_UPSTREAM="$RUNNER_TEMP/upstream"
context="$RUNNER_TEMP/port-prepared"
extension=packages/extension/README.md
paths=(
  packages/playwright-core/src packages/playwright/src packages/playwright/types
  packages/protocol packages/isomorphic packages/utils packages/injected/src packages/html-reporter/src utils
  docs/src tests/page tests/library tests/config tests/registry.md
)

tag_commit() {
  local ref="refs/tags/v$2" refs
  refs=$(git ls-remote "$1" "$ref" "$ref^{}") || return
  awk -v ref="$ref" '$2 == ref {tag=$1} $2 == ref "^{}" {peeled=$1}
    END {print (peeled ? peeled : tag)}' <<< "$refs"
}

fetch_sources() {
  [[ $FROM_SHA =~ $commit && $TO_SHA =~ $commit && $FROM_SHA != "$TO_SHA" ]]
  git init --quiet "$PW_UPSTREAM"
  git -C "$PW_UPSTREAM" fetch --no-tags --depth=1 "$upstream" "$FROM_SHA" "$TO_SHA"
  [[ $(git -C "$PW_UPSTREAM" rev-parse "$FROM_SHA^{commit}") == "$FROM_SHA" ]]
  [[ $(git -C "$PW_UPSTREAM" rev-parse "$TO_SHA^{commit}") == "$TO_SHA" ]]
  git -C "$PW_UPSTREAM" -c core.hooksPath=/dev/null checkout --detach "$TO_SHA"
  mkdir "$RUNNER_TEMP/previous-upstream"
  git -C "$PW_UPSTREAM" archive "$FROM_SHA" tests/page tests/library |
    tar -x -C "$RUNNER_TEMP/previous-upstream"
}

install_deps() {
  if [[ -z ${MISE_ERLANG_PRECOMPILED_OS:-} && ${ImageOS:-} =~ ^ubuntu([0-9]{2})$ ]]; then
    export MISE_ERLANG_PRECOMPILED_OS="ubuntu-${BASH_REMATCH[1]}.04"
  fi
  mise install erlang elixir
  mise exec -- mix deps.get
  git diff --exit-code HEAD -- mix.lock
  mise exec -- mix deps.compile
}

generate_pins_and_protocol() {
  [[ $TO =~ $stable && $NODE =~ $stable ]]
  mise exec -- mix playwright.checksums "$TO" "$NODE"
  mise exec -- mix run -e 'Playwright.Driver.install(force: true)'
  mise exec -- mix playwright.cli install --with-deps chromium
  mise exec -- mix playwright.gen.protocol "$PW_UPSTREAM"
  cp "$PW_UPSTREAM/tests/registry.md" test/upstream_registry.md
  python3 -I -B "$(dirname "$0")/upstream-port.py" pins
}

prepare_api() {
  # Stale translations need a semantic edit. Leave the facade as it is in the
  # scaffold and attach the diagnostic; final generation still uses the strict task.
  mise exec -- mix run --no-start -e '
    try do
      Mix.Task.run("playwright.gen.api", System.argv())
    rescue
      error in Mix.Error ->
        message = Exception.message(error)
        if String.starts_with?(message, "gen.api: examples for JS upstream no longer has (test/examples):\n") do
          Mix.shell().info("API generation deferred until the stale examples are ported.\n\n" <> message)
        else
          reraise error, __STACKTRACE__
        end
    end
  ' -- "$PW_UPSTREAM"
}

case "$1" in
  prepare)
    from=$(<DRIVER_VERSION)
    [[ $from =~ $stable && $TO =~ $stable && $from != "$TO" ]]
    [[ $(printf '%s\n%s\n' "$from" "$TO" | sort -V | tail -1) == "$TO" ]]
    curl -fsSL --retry 3 "https://registry.npmjs.org/playwright-core/$TO" |
      jq -e --arg version "$TO" '.version == $version and (.dist.integrity | startswith("sha512-"))' >/dev/null
    FROM_SHA=$(tag_commit "$upstream" "$from")
    TO_SHA=$(tag_commit "$upstream" "$TO")
    fetch_sources
    # The latest LTS, as upstream's utils/build/update-playwright-node.mjs.
    NODE=$(curl -fsSL --retry 3 https://nodejs.org/dist/index.json |
      jq -er 'first(.[] | select(.lts)).version | ltrimstr("v")')
    install_deps
    generate_pins_and_protocol
    mkdir "$context"
    prepare_api | tee "$context/parity.txt"
    git -C "$PW_UPSTREAM" diff --name-status --no-renames "$FROM_SHA" "$TO_SHA" -- docs/src "$extension" \
      > "$context/docs-changed.txt"
    {
      printf 'Playwright %s (%s) → %s (%s)\n\n' "$from" "$FROM_SHA" "$TO" "$TO_SHA"
      git -C "$PW_UPSTREAM" diff --stat "$FROM_SHA" "$TO_SHA"
      git -C "$PW_UPSTREAM" diff --no-ext-diff --no-textconv "$FROM_SHA" "$TO_SHA" -- "${paths[@]}" \
        "$extension" package.json package-lock.json
    } > "$context/upstream.diff"
    # Keep a deleted README in the diff, but git archive requires every path to exist.
    if git -C "$PW_UPSTREAM" cat-file -e "$TO_SHA:$extension" 2>/dev/null; then
      paths+=("$extension")
    fi
    git -C "$PW_UPSTREAM" archive --format=tar.gz --output="$context/upstream.tar.gz" "$TO_SHA" -- "${paths[@]}"
    # Parity can fail until the semantic port. Preserve diagnostics for the model.
    mise exec -- mix playwright.parity --previous-upstream "$RUNNER_TEMP/previous-upstream" >> "$context/parity.txt" 2>&1 || true
    printf 'from-sha=%s\nto-sha=%s\nnode=%s\n' "$FROM_SHA" "$TO_SHA" "$NODE" >> "$GITHUB_OUTPUT"
    ;;
  regenerate)
    fetch_sources
    install_deps
    generate_pins_and_protocol
    # The deterministic scaffold must reproduce byte for byte.
    git diff --exit-code -- DRIVER_VERSION NODE_VERSION SELENIUM_VERSION priv/driver_checksums.exs \
      lib/playwright/protocol/{validator,metainfo}.ex test/upstream_registry.md \
      README.md guides/debugging-and-ci.md test/guides/debugging_and_ci_test.exs
    ;;
  finalize)
    mise exec -- mix playwright.gen.api "$PW_UPSTREAM"
    mise exec -- mix playwright.notices "$PW_UPSTREAM"
    mise exec -- mix format
    python3 -I -B "$(dirname "$0")/upstream-port.py" checked
    ;;
  check)
    python3 -I -B "$(dirname "$0")/upstream-port.py" check-tree
    mise exec -- mix format --check-formatted
    mise exec -- mix compile --warnings-as-errors
    mise exec -- mix credo
    mise exec -- mix playwright.parity --previous-upstream "$RUNNER_TEMP/previous-upstream"
    mise exec -- mix playwright.gen.api --check "$PW_UPSTREAM"
    mise exec -- mix test --warnings-as-errors
    python3 -I -B "$(dirname "$0")/upstream-port.py" check-tree
    ;;
  *) exit 2 ;;
esac
