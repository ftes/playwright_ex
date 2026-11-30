# Architecture

Why the port is built the way it is, for contributors (not in hexdocs). The how (rules,
idioms, traps, bumping the pin) is in [`PORTING.md`](../PORTING.md); users get
[`guides/concurrency.md`](../guides/concurrency.md).

## Layers

```
Playwright                      root: upstream's Playwright class (generated), instance/1
Playwright.{Page, Locator, ...} facade generated from api.json (official names, docs, specs)
Playwright.Expect               generated matcher facade (tuple + bang)
Playwright.Promise              handle of a wait or call JS starts without await
Playwright.{PlaywrightError, TimeoutError, TargetClosedError, AbortError, ExpectError}
                                exceptions of client/errors.ts and matcherHint.ts
Playwright.Client.*             hand 1:1 port of playwright-core/src/client/*.ts
Playwright.Matchers.*           hand 1:1 port of playwright/src/matchers
Playwright.Isomorphic.*         port of packages/isomorphic (manualPromise, locatorGenerators, ...)
Playwright.Protocol.*           generated from protocol/spec/*.yml, plus a port of serializers.ts
Playwright.Runtime.*            Elixir only: connection process, heap, promises; Zones ports utils/zones.ts
Playwright.Transport.Pipe       port of utils/pipeTransport.ts (JSON off the connection process)
Playwright.OutOfProcess         port of outofprocess.ts: the driver, its pipe and the connection
Playwright.Driver               pinned driver: install, locate
Playwright.Supervisor           OTP form of outofprocess.start(): driver and connection
Playwright.Test, Playwright.Case  native ExUnit runner (see Test runner)
```

HexDocs shows the facade, the errors and the runtime entry points (`filter_modules` in
`mix.exs`). An internal function with `@doc library_api: true` (hidden by `@doc false` or its
module, seen in `Code.fetch_docs/1`) is one libraries build on (`__options__/1`,
`LocatorUtils.get_by_*_selector`): keep it stable, and change it only with a CHANGELOG note.

## Port and versions

The client is a statement-by-statement port of the official JS client at a pinned version, so a
Playwright release rolls by porting `git diff vA vB` hunks (see PORTING, "Bumping"). The JS
client is the source because it is the reference implementation: the other language clients
lag it and differ among themselves. Modules carry `@upstream "<path>"`, keep upstream's method
order (parity checks it) and mark only deviations.

Versions take upstream's major.minor with our own patch, as playwright-python does (GH #126):
`1.65.x` drives Playwright 1.65, the patch counts our fixes and driver patch bumps, and an
upstream minor gives X.Y.0. Upstream's patch can't be tracked exactly, as Hex takes strict
SemVer: `1.65.1.1` doesn't parse, `+build` doesn't order versions and `1.65.1-1` sorts before
`1.65.1`. So the README and each CHANGELOG entry name the exact driver. Our own breaking changes
ship only with an upstream minor, so `~> 1.65.0` is safe to depend on.

The driver is pinned too: `Playwright.Driver` downloads `playwright-core@<pin>` from npm
(sha512) and Node from nodejs.org (SHASUMS256, committed for six platforms; no musl, like
Playwright), lazily on first start or with `mix playwright.install`. No Node needed
beforehand, and no client-side version check: the pin matches, and remote servers reject
mismatches by the `Playwright/<pin>` user agent. `executable:` points at an npm-managed CLI
(nothing is downloaded) and `node:` at a Node binary (only `playwright-core` is); neither is
checked against the pins.
Remote browsers (`BrowserType.connect`) go through the local driver's `LocalUtils.connect` and
`JsonPipe`, as the JS client does, so there is no Elixir WebSocket client.

## Generated facade

`mix playwright.gen.api` emits every api.json member (`langs: js`) as a facade module that
names the API call for errors, validates option keys and enums, carries docs and specs, and
calls the client. A missing client function is then a compile warning, so completeness is
checked, not hoped for. Elixir-only adjustments live in `Mix.Playwright.ApiRules` (dropped
members and options, merged overloads, callback objects such as `Logger`, open maps such as
storage state and cookies, with the protocol's keys, `@result_options` for `Credentials.create`).

Upstream's `Playwright` class is the root module `Playwright`, as `require('playwright')` is the
Playwright object; `use Playwright.Root` adds its hand-written part (`instance/1`, which returns
a running supervisor's root object, and the `error` type), `@intros` in `ApiRules` its intro.

- Shapes: `name/n` returns `{:ok, v} | {:error, e}`, `name!/n` raises; sync members return
  plain values; void members return `:ok`. Options are snake_case keyword lists or maps, nested
  objects keep JS keys in both directions, so results round-trip and each object has one type.
  Optional positional arguments stay positional, options last, except where `ApiRules` lets
  the options take an optional argument's place (`orOptions`, below).
- Atoms are typo-checked, strings pass through: an enum's atom (`:no_preference`) or an event's
  (`:page_error`) that isn't in api.json raises, a string goes to the client as it is, as JS takes
  any (an event name that never fires: its listener isn't called, its `wait_for_event` times out).
- Three conveniences of `ApiRules` are deliberate, as each only adds a form a JS caller can
  write: `orOptions` (an optional argument before the options that is never a list or plain map
  may be left out, `to_have_attribute(locator, "disabled", timeout: 1)`, as JS passes
  `undefined`), route handlers of the route alone (a JS handler ignores its second argument;
  Python's take either), and `selectOption`'s `valueOrLabel` in an option map (the protocol and
  the JS client accept it; only JS's types leave it out).
- Handles are facade structs (`%Playwright.Page{}`) built from the client's
  `__struct_fields__/0`, not `@opaque` (OTP 28 opaques are nominal, which breaks cross-module
  specs). Exceptions are top-level (`Playwright.TimeoutError`, ...) with the JS message.
- Tuple forms return what the JS promise rejects with (`Facade.error?/1`: the library's errors,
  `RuntimeError` for the client's `new Error`, the protocol `ValidationError`, `JSON.DecodeError`,
  `File.Error`); anything else raises in both forms. The criterion is upstream's, so it needs no
  per-call judgment or bump step and upstream predicts it. Rejected: raising for input errors the
  client detects (`File.read/1`'s convention), as the driver's input errors (a bad selector) still
  arrive as `PlaywrightError`, so callers couldn't rely on it, and each of upstream's ~75
  `throw new Error` would need classifying. Our own Elixir-side checks (unknown option or event atom,
  RegExp translation) raise `ArgumentError`.
- Bang matchers raise `Playwright.ExpectError`, as JS's expect throws its own error (ExUnit
  reports it as a failure with the same text). Rejected: `ExUnit.AssertionError` when ExUnit is
  loaded: it is loaded in nearly every mix/iex run, so detection gains nothing and makes behaviour
  depend on the environment. Callers who want ExUnit's error wrap the call (the testing guide's
  "Assertions").
- Names that are no Elixir function names take Python's (`$eval` is `eval_on_selector`,
  `and`/`or` are `and_`/`or_`, `not` is `not_to_*` and `Expect.not_/1`): the closest official
  precedent. JS readonly fields are arity-1 functions.
- Waits JS starts without `await` return a `Playwright.Promise` where Python has an
  `expect_*`, and get the callback form too (`expect_popup(page, action)`, C#'s order). Bang
  waits exist but await at once.
- Docs render from the `spec` AST, not `comment` (admonitions, nested option bullets,
  `*Since Playwright 1.x.*` as text, not `since:` metadata, as our versions match upstream's
  only from 1.65 and an older `since` names no release of ours; events as moduledoc headings). Non-JS doc variants replace JS-only text where
  the type matches. A JS example with an Elixir translation in `test/examples` (tests, so each
  compiles and runs; `Playwright.ExampleCase`) is rendered in Elixir, keyed by the JS text; the
  rest stay JS until translated. Rejected: `iex>` doctests (scripts with no printable results or
  fixtures, and they would live in generated moduledocs) and a compile-only checker (weaker, as
  the tests give compiling for free).
- Out of scope: `launchServer`/`BrowserServer` (JS-only), `connectOverCDP(transport)`, function
  serialization, the inspector, Playwright Test (jest matchers); `Playwright.Test` is an
  ExUnit layer instead (see Test runner), whose tests give the matchers a ported `testInfo` for
  snapshot names, soft errors, steps and the test's deadline. `toPass` and `expect.poll` are
  matchers of a function (`Expect.to_pass/2`, `Expect.poll/3`), `poll`'s jest matcher an ExUnit
  assertion. `expect.soft` is `soft/1`, a receiver as `not_/1` is (`isSoft`), and
  `expect(x, message)` is `message/2` (`message`), in any order with them.
  `to_have_screenshot(target, path:)` and `to_match_aria_snapshot(target, path:)` stay, with an
  explicit path in place of a `name`, also outside a test.
- `toMatchSnapshot` is the one jest-side matcher in the facade (`Expect.to_match_snapshot/2`), as
  it is Playwright's own (`SnapshotAssertions` in api.json, `toMatchSnapshot.ts`), not jest's. Its
  receiver is a plain value, which the facade takes as it takes a function for `to_pass`: the
  receivers `"string"` and `"Buffer"` (`String.t() | {:binary, binary()}`, Value mapping), so
  `not_/1`, `soft/1` and `message/2` work as for any matcher, and `allBuiltinMatchers` holds it
  next to `customAsyncMatchers`. A plain binary is a string, as everywhere a JS API takes either:
  a screenshot is compared as an image only as `{:binary, bytes}`. Rejected: sniffing invalid
  UTF-8 as a Buffer (the extension and comparator of valid UTF-8 bytes would then differ from
  upstream's). `name` is an option, with `path`, as `to_have_screenshot`'s. Its comparators
  (`Playwright.Utils.Comparators`) run image decoding and comparison (pngjs, jpeg-js, WebP,
  pixelmatch, `ssim-cie94`) and the text diff (`diff.createPatch`) in the driver package's own
  code on its Node.js, a process per comparison that needs one: `toHaveScreenshot` compares in
  the driver over `Page._expectScreenshot`, which takes a page, and the protocol has no call for
  two buffers. Rejected: porting the decoders and pixelmatch (thousands of lines for JPEG and
  WebP, kept in sync by hand). The `:executable` driver option gives no Node.js to run it, so
  image and differing text comparisons raise there.
- Consumer requests (phoenix_test_playwright, fluffy) were checked against the official
  clients; only additive ones were kept (tuple matchers, the error `log` field,
  `to_have_screenshot` with a path, `Driver.version/0`, `mix playwright.cli`). Per-call client
  timeouts and document identity are done by callers with the official API. A lost driver is
  noticed by Browser `disconnected`: a lost local driver emits it too (pages and contexts emit
  `close` first), as `connect` does for its connection (rejected: a public `connection_pid/1`).
  Waits on anything else (a worker) reject once the old connection process stops.

## Runtime

One process per connection (`Playwright.Runtime.Conn`) owns an `ordered_set`, `:protected`
ETS table and dispatches driver messages one at a time. It is the only writer: client code runs
in the caller's process, reads rows lock-free, and sends writes as funs to run in the connection
(`Conn.run/2`). So a read-modify-write (`Heap.update/3`, `Heap.atomic/2`) is atomic, as a
synchronous JS section is, while callers in many processes overlap as async JS calls do.
`await` inside the connection raises: dispatch must not block.

`Playwright.Runtime.Heap` maps `this._x` to rows keyed `{owner_guid, local}`, so disposing an
object and everything it owns is one bounded prefix delete. Map rows carry an insertion
sequence (JS Map order). A runtime object without an owner (`new_object(module)`) lives in its
creator's process dictionary.

Promises (`Playwright.Runtime.Promise`) are messages, in two kinds. A local promise is a ref
whose result is sent to its creator, which awaits it once. A latch is a row on an owner, awaitable
any number of times from any process, rejected when its owner is disposed. A wait also monitors
the connection process of what it awaits (a latch, a call, an event): if that exits, the wait
rejects with `TargetClosedError` instead of hanging. `async/2` runs a
function in a process of its own and settles a local promise, or a latch (`owner:` an object,
`shared: true` the calling process). `void/1` fires and forgets. `then_`/`catch_` are lazy and
run in the awaiter; `race`/`all` are selective receives. The caller waits for an async
function until its first yield (`Invocation`), as JS runs that part on the caller's stack, so a
call there without frames of its own has the caller's (`ClientStackTrace`), followed through
nested async functions. It stops at a process nothing is blocked on: a `Task`, or a listener,
whose connection doesn't block on it and isn't read.

A process the client starts on one caller's behalf carries that caller's `$callers`, as a `Task`
does (`Playwright.Runtime.Callers`): an async function's (`Promise.start`), a user listener's
subscription process, and the listener processes that run a user callback (routes, WebSocket
routes and their handlers and URL matchers, bindings, locator handlers, screencast frames),
which adopt the registrant's `$callers`, captured at registration as `RouteHandler` captures its
zone. So `testInfo`, the Ecto sandbox and Mox find the test there, and an error nothing handles
(the listener sink) fails the test of the process's `$callers` and stops it, as upstream's worker
fails its current test with its first one and `_stop()`s it (`workerMain.ts` `unhandledError`):
the test's process exits with a reason that carries the error (`Process.exit/2`), which ExUnit
reports as its failure, and later ones are dropped. A test that traps exits isn't stopped. Two
deviations. Outside a test, and once its body ended, the error is logged, where upstream's
worker still fails the test during its `afterEach` hooks and teardown, and fails itself outside a
test. And the exit ends the body, so the failure's screenshots are taken at teardown, after the
test's `on_exit` callbacks, where upstream awaits `_didFinishTestFunction` before the
`afterEach` hooks. Rejected: suspending the test process for them
(`:erlang.suspend_process`), for its complexity. Shared processes (the
connection, transport, pool, supervisors, async functions started in the connection) get none.
Rejected: `$callers` in the zone, as upstream finds the test through the worker's global, not
the zone, a saved zone's `run` ends before the error reaches the sink, and listeners, bindings
and locator handlers have no saved zone upstream.

Outgoing messages are buffered and written once per turn of the connection process, which
replaces per-message writes (a subscription update arrived ~1 ms after the call it precedes) and
the baton's tick batching with its safety timer. `Playwright.Supervisor` preloads the client
modules: lazy code loading once delayed a subscription past its event.

This supersedes the baton event loop: one token per driver, client code only in its holder,
an ETS heap freed by a tracing GC. That reproduced JS ordering exactly but cost ~30 µs of token
time per call, 100-350 ms GC pauses at 20-60k rows and a cap of 1000 handles per process. On the
OTP runtime the full chromium suite went from 1257 s (61 failures) to 192 s (6) before the
concurrency audit. Counted ownership (keep the heap, count holders) was the rejected
alternative: smaller, but a missed holder becomes a new failure mode.

## Object lifetimes

JS keeps a closed object readable while referenced. Here a disposed object keeps its field rows and
settled latches while its connection retains it, so reads after close return the last values, from
any process. The Conn, the table's only writer, keeps a FIFO of disposed objects (`Conn.retain/2`):
each `__dispose__` enqueues its objects, children before their parent, then frees the oldest while
more than `@max_retained_rows` (50,000) rows are retained (`Conn.trim/2`). It never frees those of
that dispose, so what one dispose frees (a context with its pages, or a browser) stays readable,
whatever its size, at least until a later dispose trims it. A close may take several: the driver
disposes each page as it closes, and a launched browser's close (`Browser.close`, a crash, or a
close the driver starts) each context, then the browser (`server/browser.ts:173-183`,
`browserContext.ts:256-273`, `browserContextDispatcher.ts:109-111`). As trimming frees the oldest
entries first, such a close keeps all its contexts readable unless they and concurrent closes on the
connection exceed the cap. A connected browser's close ends its connection and takes no disposes:
its objects stay readable until its Conn stops (below). A server that isolates contexts
(`isolateContexts`) never disposes the browser. An object disposed under a context that is still
open (a closed page, a detached frame, a resolved BindingCall, the context's `request`, which its
close disposes first) stays with that context and joins the FIFO ahead of it when the context is
disposed: the context's own code reads some of them (`_on_close` reads `request.tracing`). A freed
object's fields raise `TargetClosedError` and writes are dropped, but `Page.is_closed`,
`BrowserContext.is_closed` and `Browser.is_connected` answer as after dispose
(`Heap.get_or_freed/3`): freed rows mean the object was disposed or its connection is gone.
Upstream's closed-state getters (`isClosed()`, `isConnected()`) never throw. `Frame.is_detached` and
`WebSocket.is_closed` are not among them: upstream's answer after their page closes isn't fixed, as
frames and websockets are disposed with their page without a detach or close event. Initializer
data, type and guid live on the handle struct and stay readable forever.

The cap is a deviation: JS keeps a disposed object while it is referenced (GC, no cap). The nearest
upstream precedent is the server's dispatcher GC, which disposes the oldest dispatchers of a type
past 10,000 (`dispatcher.ts:281-295`); this cap counts rows rather than objects, so it bounds memory
directly. The cost: 0.7 to 1.1 KB per row (handles carry their initializers; measured with
`:ets.info(table, :memory)`), so about 50 MB per connection, 100 to 370 closed contexts of one small
page (135 to 500 rows each). The bound is the cap plus the last dispose's objects, give or take the
rows written to or freed from retained objects since they were counted (few: closed objects rarely
get writes, mostly settled or freed latches), plus what open contexts keep: a long-lived open
context keeps its closed pages, detached frames and BindingCalls until it closes. Each entry's row
count is taken when it is enqueued and again before the trim frees it, as a retained object still
gets writes and loses rows. The cap bounds closed contexts per connection, not per process:
concurrent users of one connection share it. That is a regression from the process anchors this
replaced, which kept a closed context readable as long as the process that created it lived: now a
context closed earlier is freed once about 50,000 rows of later closes on its connection have gone
by, those of other tests running concurrently on one pooled connection included (JS: readable while
referenced). So read what you need soon after the close. `Playwright.Test`'s recorder reads each
page's video as the page opens (upstream reads it at the test's end, from the page objects it keeps;
the value is the same, and the video's artifact outlives page and context), so a context freed
before the test's end still has its video saved. Closing a context frees its children one by one
(linear, ~7 µs each); accepted, with no close-walk optimization.

Objects the driver collects (`gc`) are freed at once, with a tombstone so calls raise upstream's
"has been collected" error (`Conn.collected/2`). Tombstones are kept outside the FIFO, bounded
by a count of their own (10,000, the driver's per-type threshold; about 330 bytes each): the
driver collects in bulk on request-heavy pages, and counted in the FIFO they would push closed
contexts out. Past the count the oldest goes, and a call on its handle raises `TargetClosedError`
instead (deviation: JS keeps `_wasCollected` while referenced). A JSHandle disposed by itself
(`dispose`, not with its page) is freed at once too, without a tombstone: calls raise
`TargetClosedError` as in JS, and so do field reads (JS: the last preview). A remote connection's
JsonPipe is freed when disposed. An object the driver creates under the guid of a disposed one (a
reused context and its pages) ends the old one's retention, as rows are keyed by guid. A closed
remote connection's Conn stops once the processes that connected, created or closed its browser
have exited (`Browser.close` records its caller with `ChannelOwner._set_creator/1`). Latches
shared with `shared: true` go when their creator exits; `Promise.free/1` drops a wait nobody
needs. AbortSignal rows go when their creator exits.

A lost local driver's Conn hands its table to a keeper process before it stops
(`Conn.hand_off/2`), so its handles read their last state (closed, the last URL) as JS objects
stay readable while referenced. Calls and writes raise `TargetClosedError`, as the connection
process is gone; `close` of a page, context or browser returns, as JS's catches that error. The
table goes whole once every process that created or closed one of its browsers, or created one of
its contexts, has exited, or
with the supervisor (monitored, so a brutal kill counts too). `OutOfProcess` logs the loss
(`Logger.error`) with the driver's exit status, once, and not on a normal stop.

Rejected: free-on-settle (breaks late awaits of `_closedPromise` and `expect_*` handles), the
tracing GC's 500-object graveyard, and retention anchored to the processes that created or closed
a context (reads failed in a callback that outlived them, such as a case template's `on_exit`, and
a long-lived closer kept every context it closed).

## Ordering

A dispatch barrier keeps JS's guarantees: an event is handled before the reply that follows it,
and listeners run in order. Each listener is a dispatch step; the connection waits until the
listener returns or first awaits Playwright, as JS runs listeners synchronously until their
first `await`. Calls from listeners are served meanwhile, so re-entrant callbacks (routes,
bindings, locator handlers) don't deadlock. The barrier keeps a frame stack, so a nested `emit`
returns after its own listeners, in JS order. A listener process that dies releases the barrier.
A promise settled in that synchronous section (by the dispatch, a step, or a listener the barrier
waits for) wakes its awaiters once the frame stack is empty, as JS runs the continuation as a
microtask after the whole `emit`: `Browser.close` returns after the `disconnected` listeners.

Listener kinds (`Playwright.Client.EventEmitter`): user listeners (added through the facade)
get one process per subscription, FIFO; internal listeners a process per event; `on_sync/3`
runs inline in the connection for pure state updates (closest to JS, and no process hop on hot
events); mailbox subscriptions turn events into messages for waiters.

What differs from JS, accepted:
- Code after an `await` runs in the caller's process, possibly after the next event. Where an
  event the call enables reads what that code writes (bindings, locator handlers,
  `connectToBrowserType`), the statements move unchanged into a `channel_call/5` `on_reply` hook
  that runs in the connection on reply. Rejected: write-then-rollback (the handler uid comes from
  the reply).
- Check-then-subscribe is no longer one tick. Ported code subscribes first where JS relies on it
  (`# deviation: subscribe-first (OTP runtime)`, the frame's navigation waits); users get the same
  advice in the concurrency guide, with `Promise.free/1` for the unused wait.
- A waiter rejects in its own process, not inside `emit`, so "rejected before the next emit" is
  not guaranteed. A fix needs a blocking mailbox step with acks plus a per-process event buffer
  (150-250 lines, deadlock risk), and a `.catch` would still run in another process.
- An async user listener queues its subscription's later events; JS interleaves them. A
  listener blocking on non-Playwright work stalls its connection, as in JS.
- A route callback pending at teardown rejects with `TargetClosedError`, dropped unlogged; JS
  leaves it pending (which would keep a process per callback stuck).

## BEAM instead of JS runtime ports

Where JS leans on Node or the browser runtime, the BEAM or stdlib stands in, so there is less
code to keep in sync: Elixir `JSON` (with `ClientHelper.json_parse/1` mapping `null` to `:null`),
`Process.send_after/3` for timers (`Promise.timer/1`), process dictionaries for zones (inherited
by listener processes), ETS for state, `Enumerable`/`Collectable` for streams, `DateTime` for
`Date`, keyword lists for `URLSearchParams`/`FormData`. `Playwright.AbortController` is global
as in JS: signals live in an ETS table of the application, any process aborts, listeners run in
the aborting process and only send messages. Local file access is plain Elixir: `path.resolve` is
`Path.expand/1`, a failed `fs` call raises `File.Error`; Node's error texts are not imitated.

Kept as ports because the output is user-visible and must match: the MIME table, the
`URLSearchParams` serializer (byte-equal to JS), the `JSON.stringify(v, undefined, 2)` layout of
storage-state files (`:json.format` differs), and `MatcherUtils` in place of
jest-matcher-utils/pretty-format/jest-diff (ExUnit.Diff is private and colour-only).

## Value mapping

- `undefined` is `nil`, JS `null` is `:null` (JSON `null` decodes to `:null`); `X | null`
  results are `nil`, as they are handles, not JS values. The facade passes omitted optional
  arguments as `nil`, so JS defaults apply in the body.
- Bytes are `{:binary, b}` where JS branches on Buffer; binaries are strings.
- `Playwright.RegExp` is public for JS-only syntax; a `Regex` is translated to a JS regex and
  PCRE-only syntax raises. Regexes from the driver always come back as `%RegExp{}` (lossless).
- `evaluate` takes JS source; a string plus `arg` is function source (no `isFunction`, like
  Python). Elixir closures in `arg` become bindings (utilityScriptSerializers).
- Callbacks from the page are called as JS functions (`ClientHelper.call_function/2` pads or drops
  arguments to the arity); a returned `%Promise{}` is awaited; `raise` becomes a page error.
- Result maps can be passed back as options where JS does (`Credentials.create`, device
  descriptors with an ignored `default_browser_type`).

## URL globs

Globs become regexes through the driver (`LocalUtils.globToRegex`, cached per glob, base URL and
WebSocket flag), as Python, Java and .NET do. Function matchers get the URL as a `URI`
(`URI.parse/1`), Elixir's counterpart of the `URL` upstream passes; those clients pass the string,
having no such struct. It is not WHATWG-normalized and has no `searchParams`
(`URI.decode_query(uri.query || "")`). `URLPattern` has no Elixir counterpart and is dropped. A
local port of `urlMatch` with a reduced WHATWG URL was tried and reverted: 417 more lines to keep
exact for no user-visible gain.
`toHaveURL` with a base URL uses `URI.merge` plus lowercasing, less exact than WHATWG on
default ports, IDN and percent-encoding. Its expected string, relative or absolute and with or
without a base URL, isn't percent-encoded as `new URL(given, base)` encodes it, so it never
matches the browser's encoded URL when it holds non-ASCII characters or spaces: pass those encoded (`/cr%C3%A9atures`, `?q=Felix%20Felicis`). Encoding them
would be a partial WHATWG port for one matcher (#229).

## Driver language and rendering

The client announces `sdkLanguage: "javascript"`: the driver accepts only
javascript|python|java|csharp, and JS keeps its messages identical to upstream's tests, docs and
issues. So driver-rendered text (call logs, errors) stays JS. Text the client renders is Elixir:
`locatorGenerators` and `selectorParser` are ported with an Elixir factory, so `inspect(locator)`,
`to_string` and the matchers' `Locator:` line read `Page.get_by_role(page, :button, name: "Submit")`.
Of `cssParser` only its error class is ported (`selectorParser` throws it); CSS bodies stay
strings. Driver install hints name
`mix playwright.install`.

## Test runner

`Playwright.Test`'s core is native, not a port. ExUnit is the runner, as pytest, NUnit and JUnit
are for the non-JS clients, whose plugins (pytest-playwright, Playwright.NUnit, Java's
`@UsePlaywright`) it follows: Playwright Test's names and defaults (trace, screenshot and video
modes, artifact names, `testInfo.outputDir`, context defaults), and upstream's artifact code as
the model (`ArtifactsRecorder` hooks on `ClientInstrumentation`, `mergeTraceFiles`). The only
fixture the facade can't provide is a pooled browser, so it is an explicit module; contexts and
pages come from the plain API, and the user owns the ExUnit context map. Everything about the
test (recording, context defaults, soft errors, output and snapshot paths, steps) is found
through the calling process or its `$callers`, as the Ecto sandbox finds its owner. Settings with
no call site (the recording modes) are config, `use` options (compiled into a function of the
module, not put in the context) and ExUnit tags; the rest are arguments.

The behaviour, with upstream's counterpart of each option and call, is `Playwright.Test`'s
moduledoc (the reference), the pool's is `Playwright.Test.BrowserPool`'s.

Deviations the port requires:

- Closing the test's leftover contexts, last in its `on_exit`: a pooled browser outlives the test,
  where upstream's worker browser closes them later. Its request contexts left are disposed, as
  upstream's `request` fixture is.
- The test's listeners don't run as the runner closes its contexts, as upstream's do in the
  `context` fixture's teardown: the test's process, and the state linked to it, have exited (#209).
- A video of every context the test creates, not only the fixtures' (there are no context
  fixtures), and `video.show.test`'s title overlay on all of them.
- `actionTimeout`/`navigationTimeout` per context, in the listener's after-create hook (and a
  request context's `timeout`), not on the Playwright (`_setupContextOptions`): a pooled driver's
  Playwright outlives the test and serves any process.
- The test timeout's close before the timeout. Upstream fails the test, then closes its contexts
  with the reason; ExUnit kills the test process, which nothing can follow. So the test's
  recorder closes them `min(1 s, 5%)` before ExUnit's timeout (`--trace` and `:infinity` have
  none): the close's artifact steps and the failing call's reply fit in it (about 50 ms with a
  trace and a screenshot), and a test stuck outside Playwright still gets ExUnit's
  `TimeoutError`. ExUnit's clock starts at the test process's spawn, ours at the registration
  just after. A test that ends earlier cancels it. A `Browser.new_context`, `Browser.new_page`
  or `launch_persistent_context` after the close closes its context as its creation ends and fails
  with the reason: upstream's test has failed by then, and a call on the closed context would
  fail without the reason. `connect_over_cdp`'s default context is the external browser's, which
  a close may end: it is left open.
  Known difference: the close has to finish within the margin. Under heavy load it may not (it
  took 0.3-1.9 s with 18-36 busy cores), and ExUnit's kill wins: the test fails with ExUnit's
  `TimeoutError`, without our message or the call log in the console. Its trace keeps the hung
  call with its log, and `error-context.md` notes the kill. Ending the test itself at the
  deadline, as upstream does, would fix that but needs new machinery in every call's path (#356,
  deferred): accepted for now. The end-to-end timeout test accepts either outcome, checking each
  one's artifacts.
- `use Playwright.Test` as the first line of a case template's body: a template's own `setup`
  callbacks run before those its `using` brings in, so the test is registered before them. It
  takes no options, which another `setup` registering the test first would drop: they go in
  `using`, merged with the module's own at compile time.

The server's side of a test (`Playwright.Test.ServerTrace`, Elixir only) is found the other
way round: a request or LiveView process has no `$callers` leading to the test, so the app
adopts it, given the sandbox owner the browser sends. An adoption is a row of the pool's table
naming the test's recorder, so a process its `$callers` lead to an adopted one (a `Task`) finds
it too, and the recorder's end deletes them, which drops what a process outliving the test
reports. Rejected: putting the test in the adopted process's `$callers`, which would make its
errors fail the test and its code count as the test's for `info/0` and the client's listeners.
A span's parent is the recorder's innermost step in flight (`before` without `after`, kept as the
events arrive), asked at its start. The `:logger` handler runs in the logging process and
returns after two process dictionary reads for one that belongs to no test.

A pooled driver hosts one browser, as upstream's worker runs its project's, and gets one static
listener (the `runBeforeCreateBrowserContext` hooks and their siblings) that finds the creating
process's test through its `$callers` and hands the context to that test's recorder, so a test's
recording sees the contexts of all its browsers.

The pool is upstream's worker model, held by the scope that calls `browser/1` (a module's
`setup_all`, as upstream runs a file in one worker, or a test): a worker is reused warm by the
next scope of its options after a pass and replaced after a failure, at most `workers` at once,
waiters served first come first served. Where it differs from upstream's dispatcher, ExUnit owns
the scheduling: it runs modules in random order with no queue to group by options or look ahead,
so a run that mixes configurations restarts workers (one configuration per invocation), and a
scope waits inside `browser/1`. A scope that holds a worker takes further options over the cap,
so it never waits for itself. `workers` takes a positive integer only, a gap: upstream's also takes a
percentage (`"50%"`) or a numeric string (`resolveWorkers`). It defaults to half the schedulers,
upstream's number, below ExUnit's `max_cases`: each running browser test keeps a browser, a renderer and the driver busy,
while modules past `workers` wait at no cost. The drivers stop in `ExUnit.after_suite/1`, as
`mix test` halts without stopping applications (#191), and the pool starts on first use, never
with the application: a release has no ExUnit.

Upstream knows a test's result in-process (`testInfo.errors`, `status`) when it closes contexts
and keeps artifacts; ExUnit tells `on_exit` nothing. So `use Playwright.Test` brings a `test`
macro that hands the body to `ExUnit.Case.test/3` with a mark at its end and a `catch` that
notes the error and re-raises it: a test passed when it was marked and its process exited
`:shutdown`, which a monitor sees for raises, exits, throws, timeouts (`:killed`), linked crashes
and failed setups. The `catch` gives `error-context.md` the errors; failure output stays
ExUnit's, byte for byte (tested). Its `setup` registers the test and adds the test's first
`on_exit`, which runs last. The mark also takes the end-of-body screenshots
(`didFinishTestFunction`). The `on_exit/1,2` it imports in place of ExUnit's wraps the callback
in a `catch` that fails the test with the error and re-raises it, as upstream's `_failWithError`
fails it in an `afterEach` hook or a fixture's teardown: the result is `:failed` even after the
pass mark, so the artifacts are kept. Not covered: doctests and other macros' tests (no mark:
their artifacts are kept), a failure only in an `ExUnit.Callbacks.on_exit/2` callback (called
qualified), in one registered before the registration (it runs after the artifacts' `on_exit`)
or in one ExUnit kills past its timeout (it counts as passed), and a failure in a case
template's own `setup` before the registration. Rejected: reading ExUnit's own `on_exit` errors
(internal to `ExUnit.OnExitHandler`, and known only after the last callback), an ExUnit formatter (a second
piece to install; `module_finished` never comes for a module `--max-failures` stops), a
`defoverridable` wrapper of each test (renames the test's frame), and a monitor on the
`setup_all` process (its `DOWN` races the user's `on_exit`).

A crashed browser fails the remaining tests of its module, where upstream restarts its worker.
The output dir's hash takes the `parameterize:` map from the runner's `%ExUnit.Test{}` (internal
API), as ExUnit gives the context only the values, which a `setup` may overwrite.

The matchers, traces and failure reports need part of Playwright Test, so that part is ported:
`Playwright.Test.TestInfo` (`testInfo.ts`: snapshot paths, `_failWithError`, steps, `attach`),
`Playwright.Test.TestTracing` (`testTracing.ts`: `test.trace`), `step/3` (`test.step`),
`Playwright.Test.ErrorContext` (`errorContext.ts`), `Playwright.Test.GitHubFormatter`
(`reporters/github.ts`), `Playwright.Test.JSONFormatter` (`reporters/json.ts`),
`Playwright.Test.HTMLFormatter` (`reporters/html.ts`; the formatters share the native
`Playwright.Test.Report`), `Playwright.Test.BlobFormatter` (`reporters/blob.ts`) with
`Playwright.Test.TeleReporterEmitter` (`reporters/teleEmitter.ts`), and
`Playwright.Test.MergeReports` (`reporters/merge.ts`) with `Playwright.Test.TeleReceiver`
(`isomorphic/teleReceiver.ts`), with upstream source references and `-- not ported`/`# deviation:`
comments. Those ported statement by statement (`TestTracing`, `ErrorContext`, the formatters,
`MergeReports` and the two `Tele*` modules) carry `@upstream`, so parity checks their methods and order as the client's, but no runner file
needs a module, as the runner is not ported file by file. `TestInfo` keeps the test's state in the
pool's table and folds two upstream classes into native functions, so it is in `@derived` of
`Mix.Playwright.Notices`; the upstream files the native rest follows are in its `@watched`. A
bump diffs all of these (`mix playwright.runner_sources`), and parity checks the constants copied
from upstream, such as the trace format version (`@upstream_constants`).

`toPass` and `expect.poll` are ported (`matchers.ts`, `expect.ts`, `pollAgainstDeadline`), as
upstream's specs and suites ported onto `Playwright.Test` (LiveView's e2e) use them often
and a helper per suite drifted from upstream's intervals, deadlines and steps. Being matchers,
they get `expect.soft`, steps and the expect config for free; `poll`'s matcher is an ExUnit
assertion (`Expect.poll(fn -> v end, &assert(&1 == 3))`), as the jest matchers are not ported, and
an attempt's step is that `assert`'s own (its expression and `expected`, as upstream's attempt is
`toEqual(x)`'s), not a matcher step around it. Their
callbacks run in the calling process, not raced against the deadline (a running callback overruns
it), for the reason a step has no timeout. `to_pass` returns the passing attempt's value (`{:ok,
value}`, the bang form the value), where upstream resolves to `void`: a JS callback assigns what the
test reads after it to an outer `let`, which an Elixir closure can't rebind.

ExUnit's `assert` and `refute` are steps, as upstream's `expect` (#318): `use Playwright.Test`
imports `Playwright.Test.Assertions` (a module of its own, so helpers and libraries import it alone), whose macros expand to ExUnit's macro and then record a passed step (its `expected`
the `right` ExUnit's expansion binds, read after it). A failed one is recorded once, where its
`ExUnit.AssertionError` ends: a `to_pass` attempt's or the test body's `catch`, so a step of the
test's, not of the step it failed in (which fails with it); one the test rescues, or raised in a
Task, listener or `setup`, is none. The message forms, functions in ExUnit, wrap only the call in
a `try` and record their failure there. As it wraps ExUnit's macro, a module or the config can
opt out (`assert_steps: false`, at compile time, as it decides the import). Rejected: recording a failure in each step's `catch` (a
step can't tell whether its parent's records it again, after `raise e` or a rescue), a `try`
around the assertion (it scopes the bindings of `assert {:ok, x} = f()` and `assert (y = f()) >
0`), recording failures only (the passed ones are the trace's), and explicit calls
(`Playwright.Test.Assertions.assert`, which ported suites wouldn't write).

Rejected: porting the rest of Playwright Test, `createExpect` (`expect.configure`; `expect.soft`
and `expect(x, message)` are fields of the receiver, `soft/1` and `message/2`, not a configured
`expect`), a step's `timeout` (a process can't be interrupted, so the body would run in another
process, with another `self()` and mailbox, and on past the timeout; the test's timeout bounds
it). For the pool and fixtures: a browser shared by every test at once (one connection serves
any process), its one driver and browser the bottleneck. On LiveView's e2e suite it was slower
than a worker per module and failed under load, for about half the memory
([#213](https://github.com/ftes/playwright_ex/issues/213)); on an app's full e2e suite (18 cores,
`max_cases` 18) it took 106.8 s at 4.5 GB, against 93.8 s at 6.5 GB for 16 workers. Also
rejected: ambient fixtures (context keys the
runner fills in: the user owns the map), a lazy module hold (a module's first test taking the
browser for the module; a scope holds what it calls), serving waiters LIFO (first come first
served bounds every wait), an `:open` hold that outlives its scope, `fresh: true` for a cold
driver (`on_start` sets up each new one), and tags for options other than the recording modes (a
template maps its own tags). The features ExUnit can't host, with their replacements: the guide's
[Not supported](../guides/porting-playwright-test.md#not-supported).

## Mirroring upstream specs

Upstream's specs are the test suite: one module per spec file, same names and order, assertions
verbatim. The north star is to run what the non-JS clients run: specs of JS-only API, of the
in-process server (upstream's `default` mode, client and server in one Node process; we always run
as its `driver` mode does) or of the test runner stay bodiless, ruled out in
`test/upstream_not_ported.txt` against `test/upstream_registry.md` (playwright-python and -java's
mechanism, so their rule sets can be compared with `mix playwright.parity --north-star`).
Parity fails on unported registry tests, stale rules and stale skips (a reason naming a member
that now exists), so a version roll surfaces new work. Skip tags and annotations: PORTING, "Tests".

## Test infrastructure

Fixtures mirror upstream's (`Playwright.UpstreamCase`, Playwright Test's default context and
launch options, 30 s test timeout, action timeout 0). `Playwright.TestServer` ports upstream's
test server on Bandit (`compress: false`, both loopbacks on one port, HTTP/1.1 https as Node's).
WebSocket framing uses cowlib's `cow_ws` on the raw socket: Bandit's WebSock answers every close
with 1000 and hides the peer's close frame. `TestProxy` is a small `:gen_tcp` HTTP and SOCKS5
proxy. Snapshot comparison (`Playwright.Utils.Comparators`) and video decoding use the driver's
own comparator and ffmpeg.
`launchServer` specs run on the driver's `launch-server` CLI or upstream's unmodified
`remote-server-impl.js`, as Python's and Java's suites do. The suite runs on `Playwright.Test`:
each upstream and example module holds `BrowserPool.browser/1`, upstream's worker, all on one
set of options (under test, set up as Playwright Test's fixtures by `on_start`), so they reuse each
other's drivers. Cleanup closes only what a
test or module created: a passing module's driver goes on to the next. Tests of driver env vars run a second driver with its own env; under test the client keeps `__testHook*` keys per connection. Every long-lived child (servers, the
`ClientProcess` BEAM) exits on stdin EOF, so a killed test BEAM leaves no orphans
(`no_orphan_processes_test`). Upstream assets come from the pinned release cache, not vendored.
Stress and perf runs are manual, not CI.

## CI

One matrix runs chromium, firefox and webkit on one Xvfb per job, split by `mix test --partitions`
(test files round-robin) into 6 jobs for firefox and 3 each for the others; the aggregate `quality`
job is the check to require, and every job blocks it. Test failures (exit 2) are rerun once with `--failed`; compile
errors (exit 1) are not. One rerun rather than upstream's `retries: 3`, so flakes stay visible.
`max_cases` is half the schedulers on CI, like Playwright's default workers (`PW_MAX_CASES`, or the
workflow_dispatch input `max_cases`, overrides it). Headed tests run under xvfb with
`HEADED=1 --only headed`, in each browser's first partition. deps and `_build` are cached, written
on main only. A new push to a PR cancels its running CI; other runs (main, nightly, dispatched
experiments) get a group of their own, so they are never cancelled or queued. Drafts and PRs below
the top of a stack skip every job but `quality`, which reports green: the top PR's run tests the
whole stack. A daily workflow checks npm for a new release and opens a draft PR that ports it per
PORTING.
