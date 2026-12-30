# Contributing

1. `mix setup` installs dependencies, the pinned Playwright driver and Chromium.
2. `mix test`, or `mix check` for CI's lint and one browser's tests (`BROWSER`); CI also runs the
   other browsers, partitioned, and the Selenium and headed tests. Firefox and the oldest lane run only
   on main, for releases and on PRs labelled `full-ci`.
3. Porting rules: [`PORTING.md`](PORTING.md); the why behind the design:
   [`docs/architecture.md`](docs/architecture.md); agent instructions: [`AGENTS.md`](AGENTS.md).

The compatibility floor is Elixir 1.18 on OTP 27 (`.tool-versions.oldest` and `mix.lock.oldest`,
which CI's oldest lane uses). There are no runtime dependencies, so `mix.lock.oldest` holds only the
dev and test ones that lane builds with; a runtime one would be locked at its floor, the lowest
version its requirement in `mix.exs` accepts, which `DependencyFloorsTest` checks. To update it,
copy `.tool-versions.oldest` to `.tool-versions` and `mix.lock.oldest` to `mix.lock`, run
`mix deps.update <dep>`, and keep the lock as `mix.lock.oldest` once `mix deps.get` leaves it
unchanged from an empty `deps/`, as CI runs it. Then restore `.tool-versions` and `mix.lock`.
Renovate never updates `mix.lock.oldest`. When `mix.exs` no longer accepts what it locks (a raised
floor, or a dev dependency's new major), CI's oldest lane fails at setup with "deps.get changed
mix.lock.oldest"; update the lock as above. Label a PR that changes `mix.exs`'s dependencies or
`mix.lock.oldest` `full-ci`, so that lane runs on it.

## Conformance against pinned Playwright JS

These differential tests run the same deterministic inputs through Elixir and JavaScript.
The pinned JS result is the reference, including when it rejects an input.

Run `mix test --only differential --trace` after `mix setup`. These tests also run in the
regular suite. Each batch runs the pinned client in bundled Node without a browser. The
request test sends both clients to the same loopback server and compares the outgoing
protocol and public response. `JSHandle.evaluate` gets scripted protocol replies (including
errors); the expression never runs. Matcher tests supply the same query results to both clients.
`test/support/differential.cjs` uses the driver bundle and `mix playwright.upstream` sources.

Add a batch for a new behavioural boundary or a discrepancy the suite missed. Prefer a
public operation or a complete transformation. Test a helper directly when the
outer operation hides a result, such as a parser rejection. For a discrepancy, add a small
regression test at the cause and keep the input in the batch.

Tag a test `:differential` and `:tmp_dir`. Pass `Playwright.Differential.compare/4` a temp
directory, a list of `[method | arguments]` calls and the corresponding Elixir function.
Tag values JSON would lose. Record known differences by exact input and both outcomes in
the optional fourth argument, so a change on either side prompts review.

On a driver bump, run `env -u PW_UPSTREAM mix test --only differential --trace --seed 0`
before the bump, after generation and after hand-porting. Keep the inputs and known
differences fixed. Compare both outcomes for the failing input. An unchanged mismatch
predates the bump. A changed JS result points to upstream drift (check the upstream diff);
a changed Elixir result alone points to the port. Generation also changes Elixir code.
Setting `PW_UPSTREAM` alone swaps the sources but not the driver bundle.

## Previewing the docs

Label a same-repository PR `preview-docs` and open **View deployment** for its checked ExDoc
build. On a draft, only the docs and their prerequisites run. Marking it ready lets CI reuse
that build. Pushes update the same URL, `https://playwright-ex-docs-pr-<number>--ftes.rwx.run/`.
The usual stack rule applies. To retire the URL, remove the label, cancel or let any in-flight
preview finish, then run `rwx apps disable playwright-ex-docs-pr-<number>` (RWX CLI v3.39.2).
Idle sleep alone leaves the URL accessible.

## Reviewing

Besides correctness, review a change for simplicity, consistency and scope. This applies to
human and agent reviews alike.

- Prefer simplicity over deduplication. Share a rule when its implementations must change
  together. Keep similar code separate when it expresses different responsibilities or makes
  control flow easier to follow.
- Follow how the codebase already does the same thing. A new pattern needs a reason.
- A PR fixes its issue. Edge cases and gaps that predate it are follow-ups: note them
  instead of adding code for them in the PR.

## Pull requests from forks

CI runs on RWX, which runs a fork's PR only with "Enable runs on forks" on in its settings for this
repo. A maintainer then starts each run by hand, after looking at the changes, and again after each
push. The check should stay pending until then, which no fork PR has confirmed yet: merge a fork's
PR only after a link to its green RWX run on the PR's head. The logs need access to the RWX
organization, so a maintainer posts the failures. `mix check` runs lint, parity and one browser's
tests locally.

## Flaky tests

`mix playwright.flakes AW-005` shows how flaky a test is in upstream's own CI: the counts per browser
and OS, the latest error, and merged upstream PRs that name it. `upstream-flakes.yml` collects the
data weekly from the test results database that CI publishes (about a month), from runs of main only.

`flake-ranking.yml` ranks the tests that RWX's retries recovered, nightly, in its job summary and an
artifact: Captain's counts of the last 7 days, from experiments with CI's suites too, next to
[known flakes](docs/upstream-issues.md) and upstream's. It needs the `RWX_ACCESS_TOKEN` secret (`run:read`). To work
on one, start an agent with the `fix-flake` skill (`.agents/skills/fix-flake`), which measures with
`.rwx/loop.yml`.

While the repo variable `FLAKE_AGENT` is `true`, it also lets OpenCode work on one a night, in a
task of `loop.yml` on main (at most 60 minutes, $0.50, on WebKit $0.90). The top seven new ones have
a night each a week, if one failed in main's newest runs. They are picked by plain count, so firefox
and the oldest lane, which run less, rank low, and a flake fixed outside its test's file may come up
for a week. To turn it off, unset the variable, or disable the workflow with the ranking.

A maintainer follows up on each outcome:

- `FIXED`: a draft PR with the fix. Review it, as nothing else has, then mark it ready.
- `UPSTREAM`: a draft PR with a `docs/upstream-issues.md` entry. Check its evidence, then the same.
- `UNCLEAR`: an issue with what it found. The agent skips the test on that browser until it's closed.

It needs the RWX vault `flake-agent`, locked to main, with `CLAUDE_CODE_OAUTH_TOKEN`, which the
agent's shell can read, and the GitHub environment `flake-agent` with `RWX_FLAKE_TOKEN`
(`dispatch:run` for `playwright_ex-flake-agent`, `run:read`). Limit the environment to the branch
`main` before adding the secret: else any branch's workflow could read it. To download the artifact,
the token's service account needs access to the vault, which probably lets the token unlock it on
other refs too: `rwx vaults access allow --vault flake-agent --service-account flake-agent`.

For a given test now: `gh workflow run flake-ranking.yml -f test=HA-012 -f browser=webkit`.

For a tool-assisted dry run, use a clean, disposable Git checkout at the ranking's revision,
with `rwx` and OpenCode's `claude-agent` provider logged in. Run
`bash .rwx/flake-agent.sh --dry-run /path/to/pick.json` with the selector's output. OpenCode
edits the checkout; `flake_run_tests` sends its current patch to a separate RWX browser task.
The transcript includes the remote patch digest, cases, counts and timings. A `FIXED` result
gets 20 fresh invocations on the selected browser and lane. Nothing is published.

- Our CI is Linux, so compare with its Linux jobs. Headed runs are only those of its Chromium rolls,
  counted with the others.
- "Stopped" (no flake in the last 7 days where the weeks before let expect at least 3) and "newly
  flaky" (at least 3, and 3 times the expected) are hints. Upstream's fix may reach us only with the
  next bump.
- Evidence: the same failure in upstream's CI shows that upstream's client fails this way too, not
  that the rates match or that our port adds nothing. No sighting proves nothing. For more, loop
  upstream's own spec with upstream's client under the conditions ours failed in. Note a rate's
  conditions (driver version, process and browser per attempt, load): rates measured differently
  don't compare. Call a cause nobody traced unproven.

## Releasing

Releases run from a checkout of [ftes/ci](https://github.com/ftes/ci), with `gh` logged in as a
repo admin (to push `main` past its ruleset and create the tag) and `jj` and `elixir` on the PATH:

```sh
# Makes both commits in a clone and prints them; pushes nothing.
release/release.exs playwright_ex --dry-run <version>
release/release.exs playwright_ex <version>
```

It clones this repo into a temporary directory, commits "Release <version>" and "Start the next
release", pushes `main` and tags the first commit. The tag runs `.github/workflows/ci.yml`: its
`release-tests` job runs the tagged commit's tests on RWX, dispatched with the `RWX_RELEASE_TOKEN`
secret of the `release-tests` environment (limited to `v*` tags). Once they passed, its publish job
stages the release on Hex. Approve it on hex.pm; the job then creates the GitHub release.

- RWX outage, or the job lost its connection to RWX: rerun the failed job later
  (`gh run rerun <run-id> --failed`). RWX reuses the tasks that passed on that commit.
- RWX stays down: publish by hand, only if `release-tests` failed or hangs. If it passed, the
  workflow publishes.
  1. No CI tests the tagged commit then. Check that `RWX: ci.yml (push)` is green on the "Start the
     next release" commit after it, which `main`'s push ran and which should differ from the tag only in
     the version and the changelog (`git diff <tag> <commit>`), and that `mix check` passes on the tag.
  2. Stop the workflow, whose publish job starts once `release-tests` passes too: if the run isn't
     completed, `gh run cancel <run-id>`, until `gh run view <run-id> --json status,conclusion` says
     `completed`. Don't rerun it afterwards.
  3. Only then check what the publish job would: the tag is on `main` and matches `@version`. Check
     that hex.pm has no live or staged release of the version, too.
  4. As an owner of the Hex package, from a clean checkout of the tag: `mix local.hex --force`
     (`--wait` needs a recent Hex), `mix deps.get`, `mix hex.publish --wait`.
  5. Once the release is live, create the GitHub release:
     `gh release create v<version> --verify-tag --title "Playwright <version>" --notes-file <file>`
     (the version's CHANGELOG.md section; `--prerelease` for a release candidate).

`## [Unreleased]` gathers every change since the last final release, across the release
candidates. For a final release, drop the `**RC only:**` entries first: the script refuses while
they remain. `release/release.exs` lists the conventions it relies on.
