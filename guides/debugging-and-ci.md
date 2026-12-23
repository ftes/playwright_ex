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

For a CI failure, download the test's artifacts and read `error-context.md` first. It shows
the error, source and, when available, the page's ARIA snapshot. If the page changed before
the test ended, inspect the action that failed in `trace.zip`. Keep artifacts private: they
can include form values and network traffic.

Open the viewer with `mix playwright.cli show-trace trace.zip` or inspect the same trace
from a terminal. Run these commands in the same directory, substituting an action ID from
`actions` for `2`. The `snapshot` command needs Chromium (`mix playwright.install chromium`).

```sh
mix playwright.cli trace open trace.zip
mix playwright.cli trace actions
mix playwright.cli trace action 2
mix playwright.cli trace snapshot 2 --phase before
mix playwright.cli trace console
mix playwright.cli trace requests
mix playwright.cli trace close
```

If a click timed out, check the action log and the DOM snapshot for what blocked it.
If the click succeeded but the next assertion timed out, check for a console error or a
failed request after the click. `close` removes the extracted data.

### Record a trace

In ExUnit, use [Playwright.Test's recording options](test-artifacts.md#traces-screenshots-and-videos).
In a standalone script, start and stop tracing on the context:

```elixir
tracing = BrowserContext.tracing(context)
Tracing.start!(tracing, screenshots: true, snapshots: true, sources: true)
# ... the test
Tracing.stop!(tracing, path: "tmp/trace.zip")
```

[`Tracing.group!/3`](`Playwright.Tracing.group!/3`) and
[`Tracing.group_end!/1`](`Playwright.Tracing.group_end!/1`) name a group of steps.

## Explore a bug report

With the app running, use the driver's `cli` command to keep a browser open between
commands. Read the ARIA snapshot, pick a ref like `e12` from it and take another snapshot
after the page changes:

```sh
mix playwright.cli cli -s=bug open http://localhost:4000
mix playwright.cli cli -s=bug snapshot
mix playwright.cli cli -s=bug click e12
mix playwright.cli cli -s=bug snapshot
mix playwright.cli cli -s=bug close
```

`open` starts a fresh session. To reuse a login, see
[Automating your existing browser](introduction/existing-browser.md#from-the-terminal).
In IEx, `Page.aria_snapshot!(page, mode: :ai) |> IO.puts()` shows refs you can use with
`Page.get_by_ref(page, "e12") |> Locator.click!()`. In the regression test, locate the
control by its role and accessible name. Refs belong to the live page.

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

`--trace` controls ExUnit. It doesn't [record a Playwright trace](#record-a-trace).
It removes ExUnit's timeout and runs one test at a time, as Playwright Test's `--debug`
sets no timeout and one worker. Without it, ExUnit's timeout ends the test mid-inspection, and its
contexts close.

To drive the page from IEx, run the test under `iex -S mix test --trace`: `require IEx` and
`IEx.pry()` in the test stop there with `page` bound (`--breakpoints` needs `--trace` too). To
stop at a failure with the page still open, pry in an `on_exit` callback, which runs before
`Playwright.Test` closes the test's contexts:

```elixir
setup %{test_pid: test_pid} do
  if IEx.started?() do
    on_exit(fn ->
      if Playwright.Test.info(test_pid).status == :failed do
        require IEx
        IEx.pry()
      end
    end)
  end

  :ok
end
```

`Page.pause!(page)` at the prompt opens the Inspector in a headed browser (`headless: false`);
headless, it returns at once.

The driver's own logs go to stderr with `DEBUG=pw:api` in its environment:

```elixir
{Playwright.Supervisor, env: [{"DEBUG", "pw:api"}]}
```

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
      path: |
        test-results
        playwright-report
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
version, not this package's: `mix playwright.cli --version` prints it (`Version 1.66.1`, or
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
  image: mcr.microsoft.com/playwright:v1.66.1-noble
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

For one HTML report of all partitions ([Partitioned runs](test-artifacts.md#partitioned-runs)),
each partition uploads its `partition-report` and a job of its own merges them:

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    strategy:
      # A failed partition doesn't cancel the others: the report needs them all.
      fail-fast: false
      matrix:
        partition: [1, 2, 3, 4]
    steps:
      # ... checkout, setup-beam, deps.get, mix playwright.install
      - env:
          MIX_TEST_PARTITION: ${{ matrix.partition }}
        run: mix test --partitions 4 --formatter ExUnit.CLIFormatter --formatter Playwright.Test.PartitionFormatter
      - uses: actions/upload-artifact@v7
        if: ${{ !cancelled() }}
        with:
          name: partition-report-${{ matrix.partition }}
          path: partition-report

  report:
    needs: test
    # Also when a partition failed.
    if: ${{ !cancelled() }}
    runs-on: ubuntu-latest
    steps:
      # ... checkout, setup-beam, deps.get
      - uses: actions/download-artifact@v8
        with:
          pattern: partition-report-*
          # All zips in one folder.
          merge-multiple: true
          path: partition-report
      - run: MIX_ENV=test mix playwright.merge_reports partition-report --reporter html
      - uses: actions/upload-artifact@v7
        with:
          name: playwright-report
          path: playwright-report
```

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
docker run -p 3000:3000 --rm --init -it mcr.microsoft.com/playwright:v1.66.1-noble \
  npx -y playwright@1.66.1 run-server --port 3000 --host 0.0.0.0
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
