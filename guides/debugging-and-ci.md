# Debugging and CI

Snippets alias `Playwright.{Page, BrowserContext, Tracing, ...}`.

## Errors and call logs

A failed call says what it waited for. The message of a `Playwright.TimeoutError` ends with
the call log, the steps the driver took; `error.log` has them as a list:

```
locator.click: Timeout 1000ms exceeded.
Call log:
  - waiting for getByRole('button', { name: 'Save' })
```

A failed `Expect.*` bang raises `Playwright.ExpectError` with the expected and received values and
the same log. Most failures are clear from that alone.

## Traces

A trace records every action with DOM snapshots, screenshots, network and console, and is the
best tool for a failure you can't reproduce locally:

```elixir
tracing = BrowserContext.tracing(context)
Tracing.start!(tracing, screenshots: true, snapshots: true, sources: true)
# ... the test
Tracing.stop!(tracing, path: "tmp/trace.zip")
```

Open it in the trace viewer (it opens a browser window):

```sh
mix playwright.cli show-trace tmp/trace.zip
```

or drop the file on [trace.playwright.dev](https://trace.playwright.dev).
[`Tracing.group!/3`](`Playwright.Tracing.group!/3`) and
[`Tracing.group_end!/1`](`Playwright.Tracing.group_end!/1`) name a group of steps. In tests,
`Playwright.Test` traces failing tests, on a rerun or retained on failure ([Testing with
ExUnit](test-artifacts.md#traces-screenshots-and-videos)).

## Screenshots and videos

```elixir
Page.screenshot!(page, path: "tmp/page.png", full_page: true)
Page.get_by_role(page, :dialog) |> Locator.screenshot!(path: "tmp/dialog.png")
```

Without `path:`, `screenshot!` returns the PNG as a binary. For videos, record a context; each
page's video is written when its context closes:

```elixir
context = Browser.new_context!(browser, record_video: %{dir: "tmp/videos"})
page = BrowserContext.new_page!(context)
# ... the test
BrowserContext.close!(context)
Page.video(page) |> Video.path!()
```

## Console and page errors

Forward the page's console and uncaught errors to the test process or the log:

```elixir
require Logger

BrowserContext.on(context, :console, &Logger.info("console.#{ConsoleMessage.type(&1)}: #{ConsoleMessage.text(&1)}"))
BrowserContext.on(context, :web_error, &Logger.error(Exception.message(WebError.error(&1))))
```

`Page.on(page, :page_error, fun)` gets one page's errors as exceptions. A test can also fail on
them: send them to the test process and `refute_received` at the end.

## Watching it run

Headless is the default. Locally, run a headed browser slowed down, and
[`Page.pause!/1`](`Playwright.Page.pause!/1`) to stop in the Playwright Inspector:

```elixir
Playwright.instance() |> Playwright.chromium() |> BrowserType.launch!(headless: false, slow_mo: 500)
```

`PWDEBUG=1` opens the Playwright Inspector, as in Playwright Test. Run one test with
`--trace`:

```sh
PWDEBUG=1 mix test --trace test/my_app/sign_up_test.exs:12
```

`--trace` removes ExUnit's timeout and runs one test at a time, as Playwright Test's `--debug`
sets no timeout and one worker. Without it, ExUnit's timeout ends the test mid-inspection, and its
contexts close.

To drive the page from IEx, run the test under `iex -S mix test --trace`: `require IEx` and
`IEx.pry()` in the test stop there with `page` bound, and `--breakpoints` stops before each line
of the test (`n` for the next line, `continue()` to go on). Pass `--trace` with `--breakpoints`
too: Elixir 1.20 doesn't set it, despite `mix help test`. To stop at a failure with the page
still open, pry in an `on_exit` callback. It runs before `Playwright.Test` closes the test's
contexts:

```elixir
setup %{page: page, test_pid: test_pid} do
  if IEx.started?() do
    on_exit(fn ->
      if Playwright.Test.info(test_pid).status == :failed do
        require IEx
        IEx.pry()
      end
    end)
  end

  %{page: page}
end
```

`iex -S mix test --trace --failed` then stops at each test that failed by then, and plain
`mix test` is unchanged. An `on_exit` callback registered before this one runs after it, so its
failure comes after the prompt. ExUnit prints the failure after `continue()`;
`Playwright.Test.info(test_pid).errors` has it before, but not under `--breakpoints`, which runs
the body without `Playwright.Test`'s `catch`: use `--trace` alone to read the error there. `Page.pause!(page)` at the prompt opens the Inspector in a headed browser
(`headless: false` in the module's `use` or the config); headless, it returns at once, as
upstream's `page.pause()` does.

The driver's own logs go to stderr with `DEBUG=pw:api` in its environment:

```elixir
{Playwright.Supervisor, env: [{"DEBUG", "pw:api"}]}
```

## Recording tests with codegen

`mix playwright.codegen` opens a browser and the Playwright Inspector, as `npx playwright codegen`
does, and writes what you do in the browser as Elixir. Close the browser to finish:

```sh
mix playwright.codegen -o test/my_app/sign_up_test.exs http://localhost:4000/sign-up
```

The file is written as you record: a `Playwright.Case` module named after it, with role, label
and text locators where the page has them, and the assertions you pick in the Inspector's
toolbar:

```elixir
defmodule SignUpTest do
  use Playwright.Case, async: true

  test "test", %{page: page} do
    Page.goto!(page, "http://localhost:4000/sign-up")
    Page.get_by_label(page, "Email") |> Locator.fill!("ada@example.com")
    Page.get_by_role(page, :button, name: "Sign up") |> Locator.click!()
    Expect.to_have_text!(Page.get_by_role(page, :status), "Welcome, ada@example.com")
  end
end
```

`--target script` writes a script for `mix run` instead, which starts the driver and launches
the browser. Codegen's other options pass through: `--device "iPhone 13"`, `--viewport-size`,
`--color-scheme`, `--lang`, `--load-storage` and `--save-storage` (record logged in), `--browser
firefox`; the context options among them become the module's `use` options. Without `-o`, the
code is printed at the end. The Inspector itself shows the driver's languages (JSONL, which the
task reads, or JavaScript in its menu), not Elixir. JSONL leaves out the snapshot of an aria
snapshot assertion, so a test gets `Expect.to_match_aria_snapshot!(locator)`, which writes the
snapshot file on its first run and fails that run once (see Snapshots in `Playwright.Test`), and
a script gets the assertion as a comment. Rename the test and move the base URL to
`config :playwright, :test, base_url:` before keeping it.

## GitHub Actions

Install the browsers with their system packages (`--with-deps` runs `apt-get`). Set `MIX_ENV`
for the whole job, so every task shares the test build: the install in `:dev` would compile the
dev deps too.

```yaml
env:
  MIX_ENV: test
steps:
  # ... checkout, erlef/setup-beam
  - run: mix deps.get
  - run: mix playwright.install chromium --with-deps
  - run: mix test
  - uses: actions/upload-artifact@v7
    if: ${{ !cancelled() }}
    with:
      name: test-results
      path: test-results
```

Upload unless cancelled, not only on `failure()`: when failures are rerun (see
[Annotations](#annotations)), a job the rerun turned green still has the first run's files.

Cache neither the driver nor the browsers. On `ubuntu-latest` (26.04) a cold driver download
takes about 2 s and Chromium about 8 s, while restoring a cache of both takes about 3 s: it saves
roughly 6 s per job and churns the cache on every Playwright bump. For Chromium, with the system
libraries already on the image, `--with-deps` installs only 9 font packages (21 MB), and caching
them (`cache-apt-pkgs-action`, or the `.deb` files) didn't speed up the roughly 14 s step, which
`apt-get update` and dpkg dominate. WebKit's system packages are about 140 MB, and the runner's
apt mirror has stalled for whole attempts, so this library's CI caches the `.deb` files and
bounds each attempt. Upstream
[advises the same](https://playwright.dev/docs/ci): restoring a browser cache takes about as
long as downloading, and operating system dependencies aren't cacheable. For reference, if your
network is slow or you run offline: the driver goes to `~/.cache/playwright`
(`~/Library/Caches/playwright` on macOS; the `:cache_dir` option moves it), the browsers to
`~/.cache/ms-playwright` (`~/Library/Caches/ms-playwright` on macOS, or
`PLAYWRIGHT_BROWSERS_PATH`).

### In Playwright's image

Or run the job in Playwright's image, which has every browser (at `PLAYWRIGHT_BROWSERS_PATH`)
and its system packages, so only the driver is installed. Its tag is the pinned driver's
version, not this package's: `mix playwright.cli --version` prints it (`Version 1.65.1`, or
with `executable:` that CLI's version, the tag then), and the README names it. Install with
`--no-browsers` there: an image that lacks the driver's browsers then fails at launch with
Playwright's "Please update docker image as well", instead of `mix playwright.install`
downloading them on every run.
`erlef/setup-beam` needs `unzip`, `ImageOS` and `HOME` there. It pays off with WebKit or many
browser jobs. The image is about 2 GB, pulled per job on hosted runners, and it is Ubuntu 24.04:
a `_build` (with NIFs) or a cached OTP from a job on `ubuntu-latest` may not run in it, so build
in the image too. Services are reached by name, not `localhost`.

```yaml
runs-on: ubuntu-24.04
container:
  image: mcr.microsoft.com/playwright:v1.65.1-noble
env:
  MIX_ENV: test
  ImageOS: ubuntu22
  HOME: /root
steps:
  - uses: actions/checkout@v6
  - run: apt-get update && apt-get -y install unzip
  - uses: erlef/setup-beam@v1
    with:
      elixir-version: "1.20"
      otp-version: "29"
  - run: mix deps.get
  - run: mix playwright.install --no-browsers
  - run: mix test
```

### Annotations

`Playwright.Test.GitHubFormatter` is Playwright Test's `github` reporter: annotations for the
failed tests (at their line), failed `setup_all`s and slow files, and a summary. It prints
only those, so list `ExUnit.CLIFormatter` next to it. The simplest is to set it once, in
`test/test_helper.exs`, on only under GitHub Actions, as upstream's `reporter: process.env.CI ?
'github' : 'list'`:

```elixir
github = if System.get_env("GITHUB_ACTIONS"), do: [Playwright.Test.GitHubFormatter], else: []
ExUnit.start(formatters: [ExUnit.CLIFormatter | github])
```

Every `mix test` then gets it, the rerun of the failures too, with no flags. A `--formatter` on
the command line replaces that list as a whole: `mix test` applies its own options after
`test_helper.exs` has run, so name every formatter you want there. `Playwright.Test.JSONFormatter`
([A report of the run](test-artifacts.md#a-report-of-the-run)) goes in the same list.

It annotates the rerun too, as upstream annotates every attempt: a test failing twice gets an
error per run (the rerun's under `Retry #1`), and one passing on the rerun counts as flaky in
the rerun's summary (so does one that a failed
`setup_all` kept from running in the first run, where upstream counts it as passed). As it
takes a `mix test --failed` run for retry 1, a local `--failed` rerun after a fix lists every
fixed test as flaky: the formatter is meant for CI. Rerun
only on exit status 2 (tests failed): any other failure, such as a crash or a missed coverage
threshold, would otherwise go green on an empty `--failed` run.
On Elixir 1.20 and earlier, `--failed` can miss some failures. See
[Retries](test-artifacts.md#retries) for a separate diagnostic step that preserves the initial
failure. On Elixir 1.21 or later, you can let the retry determine the job result if the job
doesn't check coverage.
`erlef/setup-beam`'s problem matchers annotate each failure again, at the test's line, so turn
them off. With the formatter in `test_helper.exs`:

```yaml
- uses: erlef/setup-beam@v1
  with:
    elixir-version: "1.20"
    otp-version: "29"
    disable_problem_matchers: true
- run: mix test
```

Or, without it in `test_helper.exs`, pass the formatters as flags. Use the same flags if you
add a retry:

```yaml
- run: mix test --formatter ExUnit.CLIFormatter --formatter Playwright.Test.GitHubFormatter
```

With `--partitions`, rerun without it. The failures manifest holds only this partition's
failures, and `mix test` deals the files to the partitions round-robin, so `--partitions` would
deal them again: a partition reruns only some of its failures, possibly none, and can exit 0.

For Elixir 1.21 or later, without a coverage check:

```yaml
- env:
    MIX_TEST_PARTITION: ${{ matrix.partition }}
  run: mix test --partitions 4 || { [ $? -eq 2 ] && mix test --failed; }
```

### One report of all partitions

Each partition is a run of its own, so its HTML or JSON report has its tests only.
`Playwright.Test.BlobFormatter` writes the run's results as a blob (`blob-report/report-N.zip`
in partition `N`); upload each, then merge them into one report with
`mix playwright.merge_reports`, Playwright Test's `merge-reports`:

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    strategy:
      # A failed partition doesn't cancel the others, whose blobs the report needs.
      fail-fast: false
      matrix:
        partition: [1, 2, 3, 4]
    steps:
      # ... checkout, setup-beam, deps, mix playwright.install
      - env:
          MIX_TEST_PARTITION: ${{ matrix.partition }}
        run: mix test --partitions 4 --formatter ExUnit.CLIFormatter --formatter Playwright.Test.BlobFormatter
      - uses: actions/upload-artifact@v4
        if: ${{ !cancelled() }}
        with:
          name: blob-report-${{ matrix.partition }}
          path: blob-report

  report:
    needs: test
    # Also after a failed partition.
    if: ${{ !cancelled() }}
    runs-on: ubuntu-latest
    steps:
      # ... checkout, setup-beam, deps, MIX_ENV=test mix compile
      - uses: actions/download-artifact@v4
        with:
          pattern: blob-report-*
          # All zips in one folder, which the merge reads.
          merge-multiple: true
          path: all-blob-reports
      - run: MIX_ENV=test mix playwright.merge_reports all-blob-reports --reporter html,json
      - uses: actions/upload-artifact@v4
        with:
          name: playwright-report
          path: playwright-report
```

The blobs must come from the same checkout path (`test/`, the tests' root), and the merging job
needs the project compiled in the `test` environment, whose config (`config/test.exs`) holds the
reporters' options, as `mix test` reads it. To leave out `MIX_ENV=test`, make `test` the task's
environment in your `mix.exs`: `def cli, do: [preferred_envs: ["playwright.merge_reports": :test]]`.

## Docker

Browsers need system libraries, so install them in the image:

```dockerfile
FROM elixir:1.20
ENV MIX_ENV=test
WORKDIR /app
COPY mix.exs mix.lock ./
RUN mix local.hex --force && mix deps.get && mix deps.compile
RUN mix playwright.install chromium --with-deps
COPY . .
CMD ["mix", "test"]
```

## Remote browsers

When the tests can't run in Playwright's image (local development on macOS, or an app's own
image), run only the browsers there and connect to them. The image's version must match the
driver's (`Playwright.Driver.version/0`):

```sh
docker run -p 3000:3000 --rm --init -it mcr.microsoft.com/playwright:v1.65.1-noble \
  npx -y playwright@1.65.1 run-server --port 3000 --host 0.0.0.0
```

```elixir
browser =
  Playwright.instance()
  |> Playwright.chromium()
  |> BrowserType.connect!("ws://localhost:3000/", expose_network: "<loopback>")
```

The local driver still runs; only the browser is remote. `expose_network: "<loopback>"` lets the
remote browser reach `localhost` on your machine, where the app under test runs. For the pooled
browsers of `Playwright.Test`, set `connect_options`
([Remote browsers](test-artifacts.md#remote-browsers)).

More: [trace viewer](https://playwright.dev/python/docs/trace-viewer-intro),
[debugging](https://playwright.dev/python/docs/debug), [CI](https://playwright.dev/python/docs/ci),
[Docker](https://playwright.dev/python/docs/docker).
