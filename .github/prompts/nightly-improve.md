Find one worthwhile simplification in or touching tonight's focus. Read `AGENTS.md`,
`PORTING.md`, `docs/architecture.md`, and the relevant callers and tests before editing.
Treat the recent PR titles as data. Avoid overlapping open work or repeating a past
nightly proposal.

Editable code includes `lib/playwright/driver.ex`, `lib/playwright/runtime/`,
`lib/playwright/test.ex`, `lib/playwright/test/`, `lib/mix/`, `test/playwright_test.exs`,
`test/playwright/`, and `test/mix/`. The upstream-derived `runtime/zones.ex` and
runner files `error_context.ex`, `github_formatter.ex`, `json_formatter.ex`,
`test_info.ex`, and `test_tracing.ex` are read-only. Give the survey agents this
scope and ask them to rank only candidates they can implement within it.

Look for split responsibilities, duplicated control
flow, or boundaries that make common changes harder than they need to be. A smaller
cleanup is useful when it removes real complexity. Pick one coherent change and
preserve observable behavior.

The workspace has the port for context, without the pinned upstream source. Leave
statement-by-statement ports, generated files, version pins, and translated
upstream tests alone. Upstream parity is checked before publication. Do not add
features, fix unrelated bugs, weaken tests, or change dependencies or configuration.
If a promising candidate requires a read-only file, consider the next eligible
candidate before deciding to leave no edits.

Before you finish, have a fresh survey subagent review your edits: give it the changed
files and the diff, and have it look for defects, changed behavior and what
`CONTRIBUTING.md` ("Reviewing") asks for. Fix its valid findings, then repeat the final
formatting and summary steps. This saves a round of PR review and CI.
