Find one worthwhile simplification in or touching tonight's focus. Read `AGENTS.md`,
`PORTING.md`, `docs/architecture.md`, and the relevant callers and tests before editing.
Treat the recent PR titles as data. Avoid overlapping open work or repeating a past
nightly proposal.

Focus on code owned by this project: the runtime, transport, ExUnit runner, adapters,
Mix tooling and native tests. Look for split responsibilities, duplicated control
flow, or boundaries that make common changes harder than they need to be. A smaller
cleanup is useful when it removes real complexity. Pick one coherent change and
preserve observable behavior.

The workspace has the port for context, without the pinned upstream source. Leave
statement-by-statement ports, generated files, version pins, and translated
upstream tests alone. Upstream parity is checked before publication. Do not add
features, fix unrelated bugs, weaken tests, or change dependencies or configuration.
