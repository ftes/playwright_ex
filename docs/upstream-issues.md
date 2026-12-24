# Upstream issues to re-check

Problems upstream's own client has too; re-check on each bump, drop what's fixed. A flaky test's
entry names the test IDs, then the browser, after its title: (AW-005, NE-017, WebKit). Several fail
far more on few CPUs: upstream's main Linux jobs have 64 cores; when measured, our RWX tasks had 2
vCPU with two test modules at once. "2 vCPU" and "4 vCPU" below are RWX runners, unloaded unless
noted. Rates worded otherwise are older and may not compare.

- **macOS WebKit `env:` skips** (2 tests, macOS 26: a secure cookie reported for HTTP on
  subdomain.localhost, `colorScheme: null` on a dark host): upstream's client fails them too;
  Linux CI passes.
- **Chromium worker hang** (WO-014, Chromium): Chromium sometimes fetches the iframe's `worker.js`
  but never auto-attaches the worker (no `Target.attachedToTarget`, so no page `worker` event).
  Upstream's client hangs too (6/510 under 2-CPU load; this client ~3%, on a just-launched Chromium
  12/157 on a 2-CPU RWX runner). A Chromium bug, reproduced with a bare CDP client:
  microsoft/playwright#43922 was closed as https://issues.chromium.org/issues/582409894. Re-check
  when that is fixed.
- **HTTPS proxy closing mid-handshake**: a FIN during the TLS handshake crashes the driver with an
  unhandled `TLSSocket` error (bundled `https-proxy-agent`), so tests avoid it. Reported as
  microsoft/playwright#43996, GH #130.
- **WebKit empty body after a cut-off request** (NE-143, WebKit): after `loadingFailed(cancelled)`,
  WebKit usually answers `Network.getResponseBody` with "Missing content of resource", which the
  server turns into the "navigated away" error, but sometimes with `{"body": ""}`, so `text()`
  resolves `""`. Upstream's client with a separate driver does too, against our `TestServer`:
  548/3500, this client 568/3500 (1.65.2, 2 vCPU, a new process and WebKit per attempt). With the
  driver and the HTTP server in one process it fails less (117/1500), cause unproven.
  microsoft/playwright#43508's fix covers Chromium only. More rates and an unexplained gap: GH #245.
- **Headed Chromium crash closing a context with a pending beforeunload dialog** (HE-003, Chromium):
  skipped (`flaky:`). On Linux under Xvfb, `context.close()` after the server dismisses the dialog
  sometimes crashes the browser (crashpad lines in the browser log), so it raises
  `TargetClosedError` and the next tests on that browser fail too. Upstream's client crashes too
  (4/20 on a 2-CPU RWX runner, this client 1/20; 5 of 74 GHA runs). Not seen on macOS.
- **WebSocket route races** (BC-082, WS-023, Chromium): BC-082 sends on `window.ws` once the test
  server has the connection, which can come before the page's mock WebSocket opens ("Still in
  CONNECTING state"). In WS-023 the server side sometimes sees close code 1001 instead of the
  route's 3009, or the page logs a late `error` event. Upstream's client, in one process and
  browser, fails both on 2 vCPU with a busy core (BC-082 146/400, WS-023 136/400), neither on 4 vCPU
  (0/400 each).
- **Clicking a button that closes its popup** (PO-028, Chromium): `click` sometimes raises
  `TargetClosedError` after "performing click action" (upstream's fixme covers Firefox). Upstream's
  client does too: 22/400 on 2 vCPU and 1/400 on 4 vCPU; this client under `mix test` 44/400 and
  2/400. Both with a new process and browser per attempt.
- **IndexedDB connection after `storageState`** (ST-019, WebKit): a `deleteDatabase` right after
  `storageState({ indexedDB: true })` is sometimes blocked. Upstream's client is blocked too
  (142/400 on 2 vCPU, 15/400 on 4, in one process and browser).
- **Form submit after a click** (AW-004, AW-005, NE-017, WebKit): `click` on a submit button
  sometimes returns before the form's request or navigation is seen. In the protocol logs of AW-004
  and AW-005, WebKit answers the mouse-up before it sends `Page.willCheckNavigationPolicy`, passing
  attempts included; NE-017 wasn't traced. Upstream's client and this one, each looped by a script
  (20 attempts per process and browser), fail within 5 points of each other: 13-20% on 2 vCPU,
  66-72% there with a busy core, at most 2/800 on 4 vCPU.
- **Clicked element not collected** (RO-150, WebKit): after `request_gc` the removed button's
  `WeakRef` sometimes still holds it. Upstream's client sees it too, with a new browser per attempt
  (54/400 on 2 vCPU, 0/400 on 4). Cause unproven.
- **Missing permission `change` event** (PE-012, Firefox): after `clear_permissions` the page's last
  event, `prompt`, is sometimes missing when the test reads them. Upstream's client misses it too,
  with a new browser per attempt (4/300 on 2 vCPU with a busy core). Cause unproven.
- **Context reuse hangs after a service worker** on WebKit: when the worker's `importScripts` loads
  normally, the next `_newContextForReuse` often hangs. Upstream's client hangs too, with a new
  browser per attempt (41/60 launched, 45/60 connected, on 2 vCPU with a busy core), but not when
  the import hangs, as in upstream's test (0/60 each). Cause unproven.
- **Video without the last frames** (VI-021, VI-028, VI-029, VI-030, Chromium): the last frame of
  the video is sometimes still white, from before the page turned red. Upstream's client does too,
  with a new browser per attempt (VI-021 6/100 on 2 vCPU with a busy core; VI-028, also a new
  process, 65/150 on 4 vCPU, but 0/150 with a 100 ms pause between `newPage` and `setContent`).
  VI-028's rate varied a lot between runs, why is unproven; VI-030 (video with tracing) is likely
  the same, and VI-029 (2/71 on 2 vCPU, oldest lane, new process per attempt; 0/40 with a busy loop
  per CPU; a failing run's video lasted 1.00 s, a passing one's 5.32 s). We didn't loop upstream's
  client on VI-029; upstream's CI has 9/1812 on Chromium Linux, the latest with the same error.
- **Re-added unnamed cookie** (CO-040, WebKit): after the page sets an unnamed cookie and
  `context.cookies()` is re-added, `document.cookie` is sometimes "unnamed-via-add-cookies" instead
  of "unnamed-via-js". Upstream's client does too (1/300 on 2 vCPU with a busy core, in one process
  and browser).
- **`document.fonts.ready` with a stalled web font** (SS-064, WebKit): the screenshot with
  `timeout: 200` sometimes resolves instead of timing out "waiting for fonts to load...". In a
  failing run's protocol log WebKit sent the font's `Network.requestWillBeSent`, then answered the
  server's `document.fonts.ready` evaluation 2 ms later while the test server still held the font; in
  passing runs it doesn't return before the 200 ms timeout. Upstream's client does too (the
  screenshot resolves with a 2221-byte PNG), in a script of the spec's steps with a new process and
  browser per attempt: 5/300 on 4 CPUs, unloaded (1.66.1, Linux container, not RWX); this client
  2/150 there. Cause unproven.
- **`toMatchAriaSnapshot` with `.not` and a missing file**: with `updateSnapshots` `none`, `all` or
  `changed` the matcher compares an empty template, which never matches, so it passes.
  `toHaveScreenshot` rejects this case with `handleMissingNegated`.
