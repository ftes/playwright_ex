# Contributing

1. `mix setup` installs dependencies, the pinned Playwright driver and Chromium.
2. `mix test`, or `mix check` for CI's lint and one browser's tests (`BROWSER`); CI also runs the
   other browsers, partitioned, and the Selenium and headed tests.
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
mix.lock.oldest"; update the lock as above.

## Reviewing

Besides correctness, review a change for simplicity, consistency and scope. This applies to
human and agent reviews alike.

- Prefer the change that removes or shares code over one that adds a parallel path; logic several
  modules repeat belongs in one place.
- Follow how the codebase already does the same thing. A new pattern needs a reason.
- A PR fixes its issue. Edge cases and gaps that predate it are follow-ups: note them
  instead of adding code for them in the PR.
- On a `flaky/` PR, check that the change removes the cause of the flake rather than hiding the
  failure.

## Flaky tests

`flaky-nightly.yml` ranks the tests that RWX's retries recovered (Captain's counts of the last 7
days) in its job summary, next to how often upstream's own CI saw them flaky. OpenCode looks at one
new one a night, if it failed on main too: it opens a draft PR with a small fix or with a PORTING.md
entry, or nothing. Try the ranking with a dry run (the dispatch default). It needs the
`RWX_ACCESS_TOKEN` secret.

- Known upstream flakes are the entries under PORTING.md's "Upstream issues to re-check" that name
  test IDs and a browser. The workflow skips them until their rate on RWX triples within a week.
- A test is not looked at again while it has a `flaky/<driver>/<test>-<browser>` PR (closed ones
  count; a Playwright bump resets that), nor for 30 days after an attempt (3 if the agent's session
  failed), whose result is the run's `flaky-attempt-*` artifact. Tests that flake only headed or
  with Selenium, or share their name with another in the file, are ranked, not looked at.
- The workflow checks a patch's scope only: the paths, at most 15 files and 500 changed lines, and for
  a fix that the picked test passed 20 times in a row (its result under CPU load is only reported).
  Whether it is a good fix is for review. Nothing reviews or tests a draft (CodeRabbit may even
  approve it as skipped): mark it ready to get CI, CodeRabbit and OpenCode's review, then decide.
  OpenCode only comments, as the PR is its own app's, and reads the diff from a checkout of main.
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
release", pushes `main` and tags the first commit. The tag runs CI (`ci.yml`) on the tagged
commit; once every job passed, its publish job stages the release on Hex. Approve it on hex.pm;
the job then creates the GitHub release.

`## [Unreleased]` gathers every change since the last final release, across the release
candidates. For a final release, drop the `**RC only:**` entries first: the script refuses while
they remain. `release/release.exs` lists the conventions it relies on.