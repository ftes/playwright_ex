defmodule Mix.Playwright.ApiRules do
  @moduledoc """
  Elixir rules for `mix playwright.gen.api`, applied to the JS view of `api.json`
  (the counterpart of the Python client's `python_rules`).

  Every class and member left after these rules is generated, and the facade calls the client
  directly, so a member the client lacks is a compile warning. What is out of scope is dropped
  here, each with its reason.

    * Drops JS-only classes the Elixir client has no use for (`@dropped_classes`), and every
      member, argument and option whose type refers to one of them, also from unions
      (`URLPattern` of `url:`).
    * Interfaces the user implements (`@callback_objects`: `logger: Logger`) are no classes but
      objects of functions, one per method, with the JS keys (`logger: %{isEnabled: fn name,
      severity -> ... end, log: fn name, severity, message, args, hints -> ... end}`).
    * Drops JS-only members (`@dropped_members`), and options the JS client does not take
      (`@dropped_options`: `$eval` asserts at most 3 arguments).
    * Exception classes (`TimeoutError`) are exception modules, not handles: dropped as classes, a
      property holding one (`playwright.errors.TimeoutError`) holds the module.
    * `removeAllListeners(type)` takes an `event`, as `on/3` does (atoms accepted).
    * A storage state (`storageState/1` results, `storageState` options and arguments) is an open
      object (`"open"`): it has more fields than the docs list (`credentials`, IndexedDB), so the
      facade passes it back as it is. So are `addCookies(cookies)`: `cookies()` results carry
      protocol-only fields (`_crHasCrossSiteAncestor`) and must round-trip. Their keys are
      checked against those of protocol params (`"protocol"`, `@protocol_params`), which its
      validator would drop silently; an open object without them fails the generation.
    * A positional `timeout` is a duration (`"duration"`: `waitForTimeout(timeout)`, no `:infinity`)
      unless its member sets a default timeout (`@timeout_args`: `setDefaultTimeout(timeout)`).
    * Documents the Elixir forms of `timeout` and `signal` (a `Playwright.AbortSignal`), and
      drops notes that recommend the test runner's options instead (`Tracing`).
    * Page functions (`expression`, a `[function]|[string]` in JS) and init scripts (`script`)
      are JS source strings.
    * Waits: the JS members that the Python client has as `expect_*` (`waitForEvent`,
      `waitForRequest`, `waitForNavigation`, ...) return a promise handle (`"promise"`), as JS
      code starts them without `await`.
    * An `optionsOr<Name>` argument (`[function]|[Object]`, `waitForEvent(event, optionsOrPredicate)`)
      becomes the `options` (the object's properties, then the options'), marked `"function"`:
      the facade takes a function in their place as option `<name>`. So do the callback forms
      that start the member (`expect_event(page, event, action, predicate)`).
    * Route handlers (`function(Route, Request)`) may also take only the route, as in the
      Python client.
    * An optional argument right before the options that is never a list or a plain map (a
      string, regex, enum or handle: `toHaveAttribute(name, value?, options?)`,
      `waitForLoadState(state?, options?)`) is marked `"orOptions"`: the options may take its
      place (`to_have_attribute(locator, "disabled", timeout: 1)`).
    * Device descriptors (`Playwright.devices`) have the option keys of `Browser.newContext`
      (`user_agent:`), as in the Python client, so `new_context(browser, devices["iPhone 6"])`
      takes one as JS spreads it (`"options"`: the member whose options they are). `newContext` and
      `newPage` take their `defaultBrowserType` and ignore it (`@extra_options`, Python's too).
    * Options that JS code fills with a result of the member (`@result_options`:
      `credentials.create(known.rpId, known)`) are marked `"result"`: the facade also takes such a
      result (a map with the JS keys) as the options, ignoring its fields that are no options
      (`rpId`, which the positional argument overrides in the client too).
    * An option map of `selectOption` also takes `valueOrLabel`: the protocol and the JS client
      accept it and only JS's types leave it out, and a list can't mix strings with option maps.
    * `getByRole(role)` and `toHaveRole(role)` also take any string: the JS client does (`role:
      string`), only JS's `AriaRole` type lists the roles, and it lacks some the browser matches
      (`mark`).
    * An Elixir introduction to a class's module docs (`@intros`: the root module `Playwright`).
    * Elixir notes appended to a member's docs (`@notes`: `getProperties` returns a map, which
      does not keep the property order).
    * Prose the generator's rules for JS names in docs cannot fix (`@prose_overrides`: JS calls
      with arguments, upstream slips such as `filePaths`), and inline code they must leave alone
      (`@prose_keep`: `getByRole`'s `disabled`, also the HTML attribute).
    * Callback forms: every Python `expect_*` member (`expect_popup`) is added as a member with
      a `"callback"`: the JS member it starts (`waitForEvent`), and the event for those that have
      none in JS (`@callback_events`).

    * Assertions: `LocatorAssertions`, `PageAssertions` and `APIResponseAssertions` become one
      class, `Expect` (`Playwright.Expect`): `expect(locator).toHaveText(...)` is
      `Expect.to_have_text(locator, ...)`, as upstream's matchers are one set of functions on the
      receiver. Each matcher has a `"matcher"` (its JS name, `isNot`, the receiver classes) and a
      `not` form (`not_to_have_text`, the Python name of `expect(x).not.toHaveText`). Matchers of
      both Locator and Page (`toMatchAriaSnapshot`) take either. The `not` property is the member
      `not_` (`"negate"`: the receiver classes), as `and_`/`or_`, Java's `not()`: it wraps the
      receiver, which the matchers take too (`locator |> Expect.not_() |> Expect.to_have_text("x")`).
      `expect.soft` (not in api.json, a property of upstream's `expect` function) is the member
      `soft` (`"soften"`, with the docs of upstream's soft assertions guide): it wraps the receiver
      too, with `isSoft`, in either order with `not_`. `expect(x, message)` is the member `message`
      (`"customMessage"`, with the docs of upstream's assertions guide), a receiver as well.
      `expect(callback).toPass(options)` and
      `expect.poll(actual, options)` (not in api.json either, the test runner's) are the matchers
      `to_pass` and `poll` of a function receiver (`"Function"`, the variable `callback`), with the
      docs of upstream's assertions guide. `poll` has no `not` form, and its matcher is an argument,
      `assertion` (`"poll"`: `Playwright.Matchers.Expect.poll/3`), as the jest matchers are ExUnit's.
      Overloads are dropped, except that `toHaveAttribute(name, options)` makes `value` optional.
      `toHaveScreenshot` takes `name` as an option, which a `Playwright.Test` test resolves, or
      the snapshot file as a `path` option (`to_have_screenshot(page, path: "home.png")`), as does
      `toMatchAriaSnapshot`, in place of `expected` (`to_match_aria_snapshot(page, path: "a.aria.yml")`).
      `SnapshotAssertions`' `toMatchSnapshot` (the test runner's, of a value: `"string"` or
      `"Buffer"`, `{:binary, bytes}`) joins them the same way, `name` an option, with `path`.
      Their option docs
      name the `expect` of `config :playwright, :test` for the runner's `TestConfig.expect`.
  """

  # BrowserServer: `launchServer` is out of scope (architecture: Generated facade), browsers run
  # in the driver or remote.
  # Logger: an interface, see `@callback_objects`.
  # GenericAssertions: jest's `expect(value)` (test runner).
  # PlaywrightAssertions: `expect(locator)` itself; the matchers are functions of the receiver (`Expect`).
  # URLPattern: a JS global (`url` matchers), dropped from unions.
  # Electron, Android and `connectOverCDP(transport)` are not in the JS view of api.json.
  @dropped_classes ~w(BrowserServer Logger GenericAssertions PlaywrightAssertions URLPattern)

  # Interfaces implemented by the user: a type naming one is an object of functions.
  @callback_objects ~w(Logger)

  # "Class.member"
  # BrowserType.launchServer: out of scope (architecture: Generated facade); also dropped with
  # BrowserServer, its result.
  @dropped_members ~w(BrowserType.launchServer)

  # Exceptions (`Playwright.TimeoutError`), JS classes in api.json.
  @exception_classes ~w(TimeoutError)

  # "Class.member" => options the docs do not describe (`python_rules.js` `extraOptions`).
  @extra_options %{
    "Browser.newContext" => ["defaultBrowserType"],
    "Browser.newPage" => ["defaultBrowserType"]
  }

  # "Class.member" => the member whose options its dictionary values are.
  @descriptors %{"Playwright.devices" => "Browser.newContext"}

  # "Class.member" whose options may be one of its results (`create(known.rpId, known)`).
  @result_options ~w(Credentials.create)

  # "Class.member" whose `options` argument the client rejects.
  @dropped_options ~w(Frame.evalOnSelector Page.evalOnSelector ElementHandle.inputValue)

  # The events of the Python `expect_*` members that have no JS member (`expect_popup` is
  # `waitForEvent("popup")` in the Python client).
  @callback_events %{
    "BrowserContext.waitForConsoleMessage" => "console",
    "BrowserContext.waitForPage" => "page",
    "Page.waitForConsoleMessage" => "console",
    "Page.waitForDownload" => "download",
    "Page.waitForFileChooser" => "filechooser",
    "Page.waitForPopup" => "popup",
    "Page.waitForRequestFinished" => "requestfinished",
    "Page.waitForWebSocket" => "websocket",
    "Page.waitForWorker" => "worker"
  }

  @timeout_doc "In Elixir, `:infinity` is the same as `0`: no timeout."
  @expect_timeout_doc "Time to retry the assertion for in milliseconds, `0` for no timeout. Defaults to `timeout` in " <>
                        "`config :playwright, :test, expect: [...]` (`5000` if not set, see the configuration in " <>
                        "`Playwright.Expect`)."
  # Upstream's `helper.options.timeout ?? this.timeout`: the matcher's own config key first.
  @to_have_screenshot_timeout_doc "Time to retry the assertion for in milliseconds, `0` for no timeout. Defaults to " <>
                                    "`timeout` in `config :playwright, :test, expect: [to_have_screenshot: [...]]`, else " <>
                                    "to `timeout` in its `expect` (`5000` if not set, see the " <>
                                    "configuration in `Playwright.Expect`)."
  @signal_doc "In Elixir, a `Playwright.AbortSignal` (`Playwright.AbortController.signal/1`)."

  # Assertion classes and the classes of their receiver (`expect(receiver)`): `SnapshotAssertions`'
  # is a value, a string or a Buffer.
  @assertions %{
    "LocatorAssertions" => ["Locator"],
    "PageAssertions" => ["Page"],
    "APIResponseAssertions" => ["APIResponse"],
    "SnapshotAssertions" => ["string", "Buffer"]
  }

  # Prose the generic rules of `mix playwright.gen.api` (JS names in prose, as Elixir has them)
  # get wrong or cannot reach: "Class.member" (or "Class" for the class docs) => [{upstream text,
  # Elixir text}]. Each upstream text must still be there, so a version bump that changes it fails.
  @timeout_doc_from "The default value can be changed by using the [`method: BrowserContext.setDefaultTimeout`]."
  @page_timeout_doc "[`method: Page.setDefaultTimeout`] or [`method: BrowserContext.setDefaultTimeout`]."
  @set_input_files [{"`filePaths`", "`files`"}]
  # A duration, not a timeout: `:infinity` would never return.
  @wait_for_timeout [
    {"Waits for the given `timeout` in milliseconds.",
     "Waits for the given `timeout` in milliseconds. It rejects `:infinity`."}
  ]
  @prose_overrides %{
    # JS calls with arguments: the generic rule links only `receiver.member()`.
    "APIRequestContext" => [
      {"`page.request` is a shortcut for `page.context().request`",
       "[`method: Page.request`] is a shortcut for [`method: BrowserContext.request`] of [`method: Page.context`]"}
    ],
    "Page.pdf" => [
      {"`page.pdf({width: 100})`", "`Page.pdf(page, width: 100)`"},
      {"`page.pdf({width: '100px'})`", "`Page.pdf(page, width: \"100px\")`"},
      {"`page.pdf({width: '10cm'})`", "`Page.pdf(page, width: \"10cm\")`"}
    ],
    "Page.waitForTimeout" => @wait_for_timeout,
    "Frame.waitForTimeout" => @wait_for_timeout,
    "Locator.within" => [
      {"`page.getByRole('cell').nth(2)`", "`Page.get_by_role(page, :cell) |> Locator.nth(2)`"}
    ],
    "Playwright.errors" => [{"[`playwright.errors`](#playwright-errors)", "[`property: Playwright.errors`]"}],
    # `element.tap()` means the locator's.
    "Locator.tap" => [{"`element.tap()`", "[`method: Locator.tap`]"}],
    "Locator.dblclick" => [{"`element.dblclick()`", "[`method: Locator.dblclick`]"}],
    # The argument is `files`.
    "ElementHandle.setInputFiles" => @set_input_files,
    "FileChooser.setFiles" => @set_input_files,
    "Frame.setInputFiles" => @set_input_files,
    "Locator.setInputFiles" => @set_input_files,
    "Page.setInputFiles" => @set_input_files,
    # `colorScheme` and `media` are options.
    "Page.emulateMedia" => [
      {"through the `media` argument", "through the `media` option"},
      {"using the `colorScheme` argument", "using the `colorScheme` option"}
    ],
    # The timeout of a page's waits also follows `Page.setDefaultTimeout` (`TimeoutSettings`); also
    # their callback forms (`expect_event`).
    "Page.waitForEvent" => [
      {@timeout_doc_from, "The default value can be changed with " <> @page_timeout_doc},
      {"`*.on(event)`", "[`method: Page.on`]"}
    ],
    "Worker.waitForEvent" => [
      {@timeout_doc_from, "The default value can be changed with its page's " <> @page_timeout_doc},
      {"`*.on(event)`", "[`method: Worker.on`]"}
    ],
    "WebSocket.waitForEvent" => [
      {@timeout_doc_from, "The default value can be changed with its page's " <> @page_timeout_doc}
    ],
    # Calls return their values, `{:ok, value}`.
    "WebStorage" => [{"for the current origin via an async,", "for the current origin via a"}],
    # Listeners are added with the facade's `on/3` & co., not Node's EventEmitter.
    "Page" => [
      {"which can be handled using any of Node's native [`EventEmitter`](https://nodejs.org/api/events.html#events_class_eventemitter) " <>
         "methods, such as `on`, `once` or `removeListener`.",
       "which can be handled with [`method: Page.on`], [`method: Page.once`] or [`method: Page.off`]."}
    ],
    # An upstream slip ("Throws for elements").
    "Locator.inputValue" => [{"Throws elements that are not", "Throws for elements that are not"}]
  }

  # Members whose positional `timeout` is a timeout (`0` or `:infinity`: none), not a duration.
  @timeout_args ~w(setDefaultTimeout setDefaultNavigationTimeout)

  # "Class.member" => an Elixir note appended to its docs.
  @notes %{
    # The client returns `Map<string, JSHandle>` as a map (`# deviation:` in its `get_properties`).
    "JSHandle.getProperties" =>
      "In Elixir, the result is a map of property name to handle; unlike JS's `Map`, it does not keep the property order."
  }

  # Class => an Elixir introduction to its module docs, before upstream's: the root module
  # `Playwright` (upstream's `Playwright` class) introduces the library.
  @intros %{
    "Playwright" => """
    Elixir client for Playwright, ported 1:1 from the official JavaScript client.

    Start a driver with `Playwright.Supervisor`, then get the root object:

        {:ok, _} = Playwright.Supervisor.start_link()
        playwright = Playwright.instance()
        {:ok, browser} = Playwright.BrowserType.launch(Playwright.chromium(playwright))
        :ok = Playwright.Browser.close(browser)

    > #### `timeout: 0` means no timeout {: .warning}
    >
    > As in Playwright JS, `timeout: 0` waits forever instead of failing at once. `:infinity` is
    > the same and reads better in Elixir.

    The public API (`Playwright`, `Playwright.BrowserType`, ...) is generated from
    upstream's docs, so the docs at playwright.dev apply; the
    [Getting started](getting-started.md) and
    [From playwright.dev to Elixir](api-conventions.md) guides show how.

    ## The Playwright object\
    """
  }

  # Member name => inline code the prose rules leave alone: `getByRole`'s `disabled` is also the
  # HTML attribute.
  @prose_keep %{"getByRole" => ~w(disabled)}

  # The protocol params whose keys each member's open objects take (`"protocol"`): those it sends
  # them in (`newPage` creates a context). `APIRequest.newContext` takes any storage state as JS
  # does (`SetStorageState` in `fetch.ts`): the widest, `setStorageState`'s, its `credentials`
  # unchecked, as `PlaywrightNewRequestParams`' validator drops them unread.
  @protocol_params %{
    "APIRequest.newContext" => {"BrowserContextSetStorageStateParams", [:credentials]},
    "APIRequestContext.addCookies" => "APIRequestContextAddCookiesParams",
    "Browser.newContext" => "BrowserNewContextParams",
    "Browser.newPage" => "BrowserNewContextParams",
    "BrowserContext.addCookies" => "BrowserContextAddCookiesParams",
    "BrowserContext.setStorageState" => "BrowserContextSetStorageStateParams"
  }

  # "Class.member.arg" that an overload without it makes optional.
  @optional_args ~w(LocatorAssertions.toHaveAttribute.value)

  @doc "The assertion classes, which are `Expect` (`[method: LocatorAssertions.toHaveText]` is `Expect.to_have_text/3`)."
  def assertion_classes, do: Map.keys(@assertions)

  @doc """
  Applies the rules to the decoded `api.json` classes (the JS view), with the Python view
  (`python`) for the waits and their callback forms.
  """
  def apply(classes, python) do
    classes = classes |> callback_objects() |> expect_class()
    class_names = MapSet.new(classes, & &1["name"])

    for class <- classes, class["name"] not in @dropped_classes, class["name"] not in @exception_classes do
      expects = expect_members(python, class["name"])

      members =
        for member <- class["members"],
            "#{class["name"]}.#{member["name"]}" not in @dropped_members,
            keep?(member["type"]),
            do:
              member
              |> options_or_function()
              |> wait(expects)
              |> event_type()
              |> storage_state()
              |> select_option()
              |> any_role()
              |> extra_options("#{class["name"]}.#{member["name"]}")
              |> descriptors("#{class["name"]}.#{member["name"]}")
              |> result_options("#{class["name"]}.#{member["name"]}" in @result_options)
              |> notes("#{class["name"]}.#{member["name"]}")
              |> Map.update("spec", nil, &runner_notes/1)
              |> member("#{class["name"]}.#{member["name"]}" in @dropped_options)
              |> protocol("#{class["name"]}.#{member["name"]}")
              |> or_options(class_names)
              |> prose("#{class["name"]}.#{member["name"]}")

      callbacks =
        for expect <- expects,
            do:
              expect
              |> callback(class, members)
              |> member(false)
              |> or_options(class_names)
              |> prose("#{class["name"]}.#{expect["name"]}")

      Map.merge(class, %{
        "spec" => class["spec"] |> runner_notes() |> prose_overrides(class["name"]),
        "members" => members ++ callbacks,
        "intro" => @intros[class["name"]]
      })
    end
  end

  defp prose(member, key) do
    member = Map.merge(member, prose_overrides(Map.take(member, ["spec", "args"]), key))

    case @prose_keep[member["name"]] do
      nil -> member
      keep -> Map.put(member, "proseKeep", keep)
    end
  end

  # The overrides of `key` in the text nodes of `term` (never in code blocks).
  defp prose_overrides(term, key) do
    Enum.reduce(Map.get(@prose_overrides, key, []), term, fn {from, to}, term ->
      if not text_contains?(term, from),
        do: raise("ApiRules: prose override for #{key} no longer matches upstream: #{inspect(from)}")

      replace_text(term, from, to)
    end)
  end

  defp text_contains?(%{"type" => "code"}, _from), do: false

  defp text_contains?(%{"text" => text} = node, from) when is_binary(text),
    do: String.contains?(String.replace(text, "↵", " "), from) or text_contains?(Map.delete(node, "text"), from)

  defp text_contains?(map, from) when is_map(map), do: Enum.any?(Map.values(map), &text_contains?(&1, from))
  defp text_contains?(list, from) when is_list(list), do: Enum.any?(list, &text_contains?(&1, from))
  defp text_contains?(_term, _from), do: false

  # Upstream breaks lines with `↵`: matched as spaces.
  defp replace_text(%{"type" => "code"} = node, _from, _to), do: node

  defp replace_text(map, from, to) when is_map(map) do
    Map.new(map, fn
      {"text", text} when is_binary(text) -> {"text", replace_soft(text, from, to)}
      {k, v} -> {k, replace_text(v, from, to)}
    end)
  end

  defp replace_text(list, from, to) when is_list(list), do: Enum.map(list, &replace_text(&1, from, to))
  defp replace_text(term, _from, _to), do: term

  defp replace_soft(text, from, to) do
    pattern = from |> String.split(" ") |> Enum.map_join("[ ↵]", &Regex.escape/1)
    # Unicode: `↵` is one character in the class.
    String.replace(text, Regex.compile!(pattern, "u"), to)
  end

  # Notes that point to the test runner's options instead (`Tracing`: "enable tracing in your
  # config file").
  defp runner_notes(spec) when is_list(spec),
    do: Enum.reject(spec, &(&1["type"] == "note" and inspect(&1["children"]) =~ "/docs/api/class-testoptions"))

  defp runner_notes(spec), do: spec

  # `logger: Logger` is `logger: {isEnabled: function, log: function}`, the methods as functions.
  defp callback_objects(classes) do
    objects =
      for %{"name" => name} = class <- classes, name in @callback_objects, into: %{} do
        properties =
          for method <- class["members"] do
            type = %{
              "name" => "function",
              "args" => Enum.map(method["args"], & &1["type"]),
              "returnType" => method["type"]
            }

            method |> Map.drop(["args"]) |> Map.merge(%{"kind" => "property", "type" => type})
          end

        {name, %{"name" => "Object", "expression" => "[#{name}]", "properties" => properties}}
      end

    replace_types(classes, objects)
  end

  # Types are maps with a `name` (classes have `members`).
  defp replace_types(%{"name" => name} = type, objects)
       when is_map_key(objects, name) and not is_map_key(type, "members"),
       do: objects[name]

  defp replace_types(map, objects) when is_map(map), do: Map.new(map, fn {k, v} -> {k, replace_types(v, objects)} end)
  defp replace_types(list, objects) when is_list(list), do: Enum.map(list, &replace_types(&1, objects))
  defp replace_types(value, _objects), do: value

  # The assertion classes merged into `Expect`, after the other classes.
  defp expect_class(classes) do
    {assertions, others} = Enum.split_with(classes, &Map.has_key?(@assertions, &1["name"]))

    matchers =
      for class <- Enum.sort_by(assertions, &(&1["name"] != "LocatorAssertions")),
          member <- class["members"],
          member["kind"] == "method" and member["overloadIndex"] == 0,
          do: class |> matcher(member) |> overload_examples(class)

    members =
      matchers
      |> Enum.group_by(& &1["alias"])
      |> Map.values()
      |> Enum.sort_by(fn [first | _] -> Enum.find_index(matchers, &(&1 == first)) end)
      |> Enum.map(&merge_receivers/1)
      |> Enum.flat_map(&[&1, not_matcher(&1)])

    members = members ++ [to_pass(), not_matcher(to_pass()), poll()]
    receivers = members |> Enum.flat_map(& &1["matcher"]["receivers"]) |> Enum.uniq()

    members = [
      negate(Enum.find(assertions, &(&1["name"] == "LocatorAssertions")), receivers),
      soften(receivers),
      custom_message(receivers) | members
    ]

    spec =
      [
        %{
          "type" => "text",
          "text" =>
            "Web-first assertions: the methods of `LocatorAssertions`, `PageAssertions` and `APIResponseAssertions`, " <>
              "as functions of their receiver, and `SnapshotAssertions`' `to_match_snapshot/2` of a value."
        },
        %{
          "type" => "text",
          "text" =>
            "`expect(locator).toHaveText(expected)` is " <>
              "`to_have_text(locator, expected)`, `expect(locator).not.toHaveText(expected)` is " <>
              "`not_to_have_text(locator, expected)` or `locator |> not_() |> to_have_text(expected)`, and " <>
              "a soft assertion is `locator |> soft() |> to_have_text(expected)` (see `soft/1`). " <>
              "They retry until the expectation is met or the timeout " <>
              "(5 seconds by default, see Configuration below) passes, then return `:ok` or `{:error, %Playwright.ExpectError{}}` " <>
              "whose `matcherResult` mirrors JS; the bang forms raise the `Playwright.ExpectError` " <>
              "([Testing with ExUnit](testing-with-exunit.md) shows how to wrap it in an `ExUnit.AssertionError`)."
        }
        | Enum.find(assertions, &(&1["name"] == "LocatorAssertions"))["spec"]
      ] ++ [%{"type" => "text", "text" => "## Configuration\n\n" <> Playwright.Matchers.Expect.__config_doc__()}]

    others ++ [%{"name" => "Expect", "since" => "v1.17", "spec" => spec, "extends" => nil, "members" => members}]
  end

  defp matcher(class, member) do
    args =
      for arg <- member["args"] do
        arg = expect_options(arg, member["alias"])

        if "#{class["name"]}.#{member["alias"]}.#{arg["name"]}" in @optional_args,
          do: %{arg | "required" => false},
          else: arg
      end

    receivers = Map.fetch!(@assertions, class["name"])
    {member, args} = snapshot_path(member, args)

    Map.merge(member, %{
      "args" => args,
      "matcher" => %{"name" => member["alias"], "isNot" => false, "receivers" => receivers}
    })
  end

  # A member an overload makes an argument optional of shows that overload's examples too
  # (`toHaveAttribute(name)`: "Assert attribute existence").
  defp overload_examples(member, class) do
    if Enum.any?(member["args"], &("#{class["name"]}.#{member["alias"]}.#{&1["name"]}" in @optional_args)) do
      examples =
        for overload <- class["members"],
            overload["alias"] == member["alias"] and overload["overloadIndex"] != 0,
            node <- overload["spec"] || [],
            node["type"] == "code",
            do: node

      Map.update!(member, "spec", &(&1 ++ examples))
    else
      member
    end
  end

  # Matcher options: the test runner's `TestConfig.expect` is `config :playwright, :test`'s `expect`.
  defp expect_options(%{"name" => "options", "type" => %{"properties" => props}} = options, matcher) do
    timeout_doc = if matcher == "toHaveScreenshot", do: @to_have_screenshot_timeout_doc, else: @expect_timeout_doc

    props =
      for prop <- props do
        if prop["name"] == "timeout",
          do: %{prop | "spec" => [%{"type" => "text", "text" => timeout_doc}]},
          else: Map.update!(prop, "spec", &expect_config_doc/1)
      end

    put_in(options, ["type", "properties"], props)
  end

  defp expect_options(arg, _matcher), do: arg

  defp expect_config_doc(text) when is_binary(text),
    do:
      String.replace(
        text,
        "`TestConfig.expect`",
        "`expect` in `config :playwright, :test` (see the configuration in `Playwright.Expect`)"
      )

  defp expect_config_doc(spec) when is_list(spec), do: Enum.map(spec, &expect_config_doc/1)
  defp expect_config_doc(node) when is_map(node), do: Map.new(node, fn {k, v} -> {k, expect_config_doc(v)} end)
  defp expect_config_doc(value), do: value

  # `toHaveScreenshot(name, options)`: `name` is an option (the object form `{ name }` of
  # upstream's `nameOrOptions`), and `path` its stand-in outside a `Playwright.Test` test.
  defp snapshot_path(%{"alias" => "toHaveScreenshot"} = member, args) do
    [%{"name" => "name"} = name, %{"name" => "options"} = options] = args

    name_option =
      Map.merge(name, %{
        "alias" => "name",
        "required" => false,
        "spec" =>
          name["spec"] ++
            [
              %{
                "type" => "text",
                "text" =>
                  "In Elixir, a test of `Playwright.Test` resolves it to a file (see \"Snapshots\" in its " <>
                    "docs), and with neither `:name` nor `:path` names the snapshot after the test. On failure the " <>
                    "`-actual`, `-expected`, `-previous` and `-diff` images are written to the test's output dir."
              }
            ]
      })

    path =
      path_option(
        name,
        "The snapshot file, in place of `:name`, required outside a `Playwright.Test` test. Must have a `.png` " <>
          "or `.webp` extension. A missing snapshot is written (see `:update_snapshots` in the configuration of " <>
          "`Playwright.Expect`); on failure the `-actual`, `-expected`, `-previous` and `-diff` images are written next to it."
      )

    options = update_in(options, ["type", "properties"], &[name_option, path | &1])

    usage = %{
      "type" => "code",
      "codeLang" => "elixir",
      "lines" => [
        ~s{Expect.to_have_screenshot!(page, name: "image.png")},
        "",
        "# Outside a Playwright.Test test",
        ~s{Expect.to_have_screenshot!(page, path: "test/snapshots/image.png")}
      ]
    }

    spec =
      member["spec"]
      |> Enum.reject(&(&1["text"] == "Note that screenshot assertions only work with Playwright test runner."))
      |> Enum.map(&if(&1["type"] == "code", do: usage, else: &1))

    {%{member | "spec" => spec}, [options]}
  end

  # `toMatchAriaSnapshot(options)`: the overload that reads a file, its `name` an option, and
  # `path` its stand-in outside a `Playwright.Test` test.
  defp snapshot_path(%{"alias" => "toMatchAriaSnapshot"} = member, args) do
    [%{"name" => "expected"} = expected, %{"name" => "options"} = options] = args

    name =
      Map.merge(expected, %{
        "name" => "name",
        "alias" => "name",
        "required" => false,
        "type" => %{"expression" => "[string]", "name" => "string"},
        "spec" => [
          %{
            "type" => "text",
            "text" =>
              "Name of the snapshot to store in the snapshot folder corresponding to this test. Generates " <>
                "sequential names if not specified."
          },
          %{
            "type" => "text",
            "text" =>
              "In Elixir, in place of `expected`: a test of `Playwright.Test` resolves it to a file (see " <>
                "\"Snapshots\" in its docs), and with neither `expected`, `:name` nor `:path` names the snapshot " <>
                "after the test."
          }
        ]
      })

    path =
      path_option(
        expected,
        "The snapshot file, in place of `expected` or `:name`. Its content is the expected snapshot. A missing " <>
          "snapshot is written, unless `:update_snapshots` is `:none` or the matcher is negated. With " <>
          "`:update_snapshots` set to `:all` it is always rewritten, with `:changed` when it differs (see the " <>
          "configuration of `Playwright.Expect`)."
      )

    options = update_in(options, ["type", "properties"], &[name, path | &1])

    usage = %{
      "type" => "code",
      "codeLang" => "elixir",
      "lines" => [
        ~s{Expect.to_match_aria_snapshot!(page, name: "body.aria.yml")},
        "",
        "# Outside a Playwright.Test test",
        ~s{Expect.to_match_aria_snapshot!(page, path: "test/snapshots/body.aria.yml")}
      ]
    }

    {Map.update!(member, "spec", &(&1 ++ [usage])), [%{expected | "required" => false}, options]}
  end

  # `toMatchSnapshot(name, options)`: `name` is an option (the object form `{ name }` of
  # upstream's `nameOrOptions`, overload #2), and `path` its stand-in outside a `Playwright.Test`
  # test. The value is a string, or `{:binary, bytes}` for a Buffer.
  defp snapshot_path(%{"alias" => "toMatchSnapshot"} = member, args) do
    [%{"name" => "name"} = name, %{"name" => "options"} = options] = args

    name_option =
      Map.merge(name, %{
        "alias" => "name",
        "required" => false,
        "spec" =>
          name["spec"] ++
            [
              %{
                "type" => "text",
                "text" =>
                  "In Elixir, a test of `Playwright.Test` resolves it to a file (see \"Snapshots\" in its " <>
                    "docs), and with neither `:name` nor `:path` names the snapshot after the test, with the " <>
                    "extension of the value: `.txt` for a string, `.png`, `.jpg` or `.webp` for such an image, else " <>
                    "`.dat`. On failure the `-actual`, `-expected` and `-diff` files are written to the test's output dir."
              }
            ]
      })

    path =
      path_option(
        name,
        "The snapshot file, in place of `:name`, required outside a `Playwright.Test` test. Its extension picks " <>
          "the comparison: images (`.png`, `.jpg`, `.jpeg`, `.webp`) pixel by pixel, which takes a " <>
          "`{:binary, bytes}` value; any other extension compares a string as text (a missing trailing newline " <>
          "aside) and a `{:binary, bytes}` value byte by byte, except `.txt`, which takes only a string. A missing " <>
          "snapshot is written (see `:update_snapshots` in the configuration of " <>
          "`Playwright.Expect`); on failure the `-actual`, `-expected` and `-diff` files are written next to it."
      )

    options = update_in(options, ["type", "properties"], &[name_option, path | &1])

    usage = %{
      "type" => "code",
      "codeLang" => "elixir",
      "lines" => [
        ~s{Expect.to_match_snapshot!(Page.content!(page), name: "page.txt")},
        "",
        "# A Buffer is {:binary, bytes}: an image is compared pixel by pixel.",
        ~s|Expect.to_match_snapshot!({:binary, Page.screenshot!(page)}, name: "landing-page.png", max_diff_pixels: 27)|,
        "",
        "# Path segments",
        ~s|Expect.to_match_snapshot!({:binary, Page.screenshot!(page)}, name: ["landing", "step2.png"])|,
        "",
        "# Outside a Playwright.Test test",
        ~s{Expect.to_match_snapshot!(Page.content!(page), path: "test/snapshots/page.txt")}
      ]
    }

    text =
      "In Elixir, the value is a string, or `{:binary, bytes}` for a Buffer: wrap binary data such as " <>
        "`Page.screenshot!/2`'s, as a plain binary is a string, compared as text. Images, and the diff of text " <>
        "that differs, are compared by the driver's own code on its Node.js, which the `:executable` driver " <>
        "option doesn't give (see `Playwright.Driver`)."

    spec =
      member["spec"]
      |> Enum.reject(&(&1["text"] == "Note that matching snapshots only work with Playwright test runner."))
      |> Enum.map(&if(&1["type"] == "code", do: usage, else: &1))
      |> Kernel.++([%{"type" => "text", "text" => text}])

    {%{member | "spec" => spec}, [options]}
  end

  defp snapshot_path(member, args), do: {member, args}

  defp path_option(arg, doc) do
    Map.merge(arg, %{
      "name" => "path",
      "alias" => "path",
      "required" => false,
      "type" => %{"expression" => "[string]", "name" => "string"},
      "spec" => [%{"type" => "text", "text" => doc}]
    })
  end

  # A matcher of several assertion classes: one member with every receiver and every option.
  defp merge_receivers([member]), do: member

  defp merge_receivers([first | rest]) do
    receivers = Enum.flat_map([first | rest], & &1["matcher"]["receivers"])

    props = for m <- [first | rest], %{"name" => "options"} = arg <- m["args"], p <- arg["type"]["properties"], do: p
    props = Enum.uniq_by(props, & &1["name"])

    args =
      for arg <- first["args"],
          do: if(arg["name"] == "options", do: put_in(arg, ["type", "properties"], props), else: arg)

    put_in(%{first | "args" => args}, ["matcher", "receivers"], receivers)
  end

  # `expect(x).not`: `not_(x)`, a negated receiver (`"negate"`), from `LocatorAssertions.not`.
  defp negate(class, receivers) do
    %{"kind" => "property"} = member = Enum.find(class["members"], &(&1["name"] == "not"))

    text =
      "In Elixir, `not_/1` wraps the receiver, which every matcher takes too: " <>
        "`locator |> Expect.not_() |> Expect.to_contain_text(\"error\")` is " <>
        "`Expect.not_to_contain_text(locator, \"error\")`. As JS has no `expect(x).not.not`, a negated " <>
        "receiver is not negated again: `not_/1` and the `not_to_*` matchers raise `ArgumentError` for one."

    Map.merge(member, %{
      "kind" => "method",
      "args" => [],
      "type" => nil,
      "spec" => member["spec"] ++ [%{"type" => "text", "text" => text}],
      "negate" => receivers
    })
  end

  # `expect.soft(x)`: `soft(x)`, a soft receiver (`"soften"`). Not in api.json: the docs are
  # upstream's soft assertions guide (`docs/src/test-assertions-js.md`).
  defp soften(receivers) do
    %{
      "name" => "soft",
      "alias" => "soft",
      "kind" => "method",
      "args" => [],
      "type" => nil,
      "langs" => %{},
      "spec" => [
        %{
          "type" => "text",
          "text" =>
            "By default, failed assertion will terminate test execution. Playwright also supports *soft assertions*: " <>
              "failed soft assertions **do not** terminate test execution, but mark the test as failed."
        },
        %{
          "type" => "code",
          "codeLang" => "js",
          "lines" => [
            "// Make a few checks that will not stop the test when failed...",
            "await expect.soft(page.getByTestId('status')).toHaveText('Success');",
            "await expect.soft(page.getByTestId('eta')).toHaveText('1 day');",
            "",
            "// ... and continue the test to check more things.",
            "await page.getByRole('link', { name: 'next page' }).click();",
            "await expect.soft(page.getByRole('heading', { name: 'Make another order' })).toBeVisible();"
          ]
        },
        %{"type" => "text", "text" => "Note that soft assertions only work with Playwright test runner."},
        %{
          "type" => "text",
          "text" =>
            "In Elixir, `soft/1` wraps the receiver as `not_/1` does, in either order: " <>
              "`locator |> Expect.soft() |> Expect.not_()` is `expect.soft(locator).not`, and the `not_to_*` matchers " <>
              "take a soft receiver too. In a `Playwright.Test` test, a failed soft matcher returns `:ok` (the bang " <>
              "form too) and the test fails at the end of its body with all its errors. Outside such a test it fails " <>
              "as any matcher."
        }
      ],
      "soften" => receivers
    }
  end

  # `expect(x, message)`: `message(x, message)`, a receiver with a custom message
  # (`"customMessage"`). Not in api.json: the docs are upstream's assertions guide
  # (`docs/src/test-assertions-js.md`, "Custom expect message").
  defp custom_message(receivers) do
    %{
      "name" => "message",
      "alias" => "message",
      "kind" => "method",
      "args" => [],
      "type" => nil,
      "langs" => %{},
      "spec" => [
        %{"type" => "text", "text" => "You can specify a custom expect message, for example:"},
        %{
          "type" => "code",
          "codeLang" => "js",
          "lines" => ["await expect(page.getByText('Name'), 'should be logged in').toBeVisible();"]
        },
        %{
          "type" => "text",
          "text" =>
            "This message will be shown in reporters, both for passing and failing expects, providing more context " <>
              "about the assertion."
        },
        %{
          "type" => "text",
          "text" =>
            "In Elixir, `message/2` wraps the receiver as `not_/1` and `soft/1` do, in any order with them: " <>
              "`locator |> Expect.soft() |> Expect.message(\"my soft assertion\")` is a soft assertion with a " <>
              "custom message. The message is the matcher's step title in a " <>
              "`Playwright.Test` test and the first paragraph of its `Playwright.ExpectError`. A `:message` " <>
              "option of `poll/3` wins over it."
        }
      ],
      "customMessage" => receivers
    }
  end

  # `expect(callback).toPass(options)`: not in api.json (the test runner's). The docs are upstream's
  # assertions guide (`docs/src/test-assertions-js.md`, `expect.toPass`).
  defp to_pass do
    %{
      "name" => "toPass",
      "alias" => "toPass",
      "kind" => "method",
      "since" => "v1.29",
      "langs" => %{},
      # Elixir only: the passing attempt's value, which a JS callback assigns to an outer `let`.
      "type" => %{"name" => "any"},
      "args" => [
        retry_options([
          intervals_option(),
          %{
            "name" => "timeout",
            "required" => false,
            "type" => %{"name" => "float"},
            "spec" => [
              text(
                "Time to retry the callback for in milliseconds. Defaults to `0`: until the test's timeout (none outside " <>
                  "a `Playwright.Test` test), not the matchers' `timeout`. A default other than `0` is `:to_pass` in " <>
                  "`config :playwright, :test, expect: [...]` (see the configuration in `Playwright.Expect`). Within a " <>
                  "test, it " <>
                  "ends before the test's timeout."
              )
            ]
          }
        ])
      ],
      "spec" => [
        text("You can retry blocks of code until they are passing successfully."),
        js([
          "await expect(async () => {",
          "  const response = await page.request.get('https://api.example.com');",
          "  expect(response.status()).toBe(200);",
          "}).toPass();"
        ]),
        text("You can also specify custom timeout and retry intervals:"),
        js([
          "await expect(async () => {",
          "  const response = await page.request.get('https://api.example.com');",
          "  expect(response.status()).toBe(200);",
          "}).toPass({",
          "  // Probe, wait 1s, probe, wait 2s, probe, wait 10s, probe, wait 10s, probe",
          "  // ... Defaults to [100, 250, 500, 1000].",
          "  intervals: [1_000, 2_000, 10_000],",
          "  timeout: 60_000",
          "});"
        ]),
        text("Note that by default `toPass` has timeout 0 and does not respect custom expect timeout."),
        text(
          "In Elixir, the callback runs in the calling process and passes once it returns. A failure in it (a raise " <>
            "such as an `ExUnit.AssertionError` or a `Playwright.ExpectError`, an exit) is retried; the last one is " <>
            "in the timeout's message. A callback still running at the deadline is not interrupted. A soft receiver " <>
            "(`callback |> Expect.soft() |> Expect.to_pass()`) works as for any matcher."
        ),
        text(
          "In Elixir, `to_pass!/2` returns the callback's value of the attempt that passed (`to_pass/2`: `{:ok, value}`), " <>
            "which a JS callback assigns to an outer `let` (an Elixir closure can't):"
        ),
        %{
          "type" => "code",
          "codeLang" => "elixir",
          "lines" => [
            "box =",
            "  Expect.to_pass!(fn ->",
            "    box = Locator.bounding_box!(locator)",
            "    assert box.width == 30",
            "    box",
            "  end)"
          ]
        },
        text(
          "A soft one that fails returns `nil` (`{:ok, nil}`), a negated one (`Expect.not_/1`) `:ok`, as `not_to_pass/2`."
        )
      ],
      "matcher" => %{"name" => "toPass", "isNot" => false, "receivers" => ["Function"]}
    }
  end

  # `expect.poll(actual, options).toBe(expected)`: not in api.json (the test runner's). The docs
  # are upstream's assertions guide (`expect.poll`).
  defp poll do
    %{
      "name" => "poll",
      "alias" => "poll",
      "kind" => "method",
      "since" => "v1.21",
      "langs" => %{},
      "type" => %{"name" => "void"},
      "args" => [
        %{
          "name" => "assertion",
          "required" => true,
          "type" => %{"name" => "function", "args" => [%{"name" => "any"}]},
          "spec" => [
            text(
              "Called with each value of `callback`, the place of a jest matcher (`.toBe(200)`): an ExUnit " <>
                "assertion (`&assert(&1 == 200)`), which raises until the value is right."
            )
          ]
        },
        retry_options([
          intervals_option(),
          %{
            "name" => "message",
            "required" => false,
            "type" => %{"name" => "string"},
            "spec" => [text("A custom expect message, for the step title and the error.")]
          },
          %{
            "name" => "timeout",
            "required" => false,
            "type" => %{"name" => "float"},
            "spec" => [text(@expect_timeout_doc)]
          }
        ])
      ],
      "spec" => [
        text("You can convert any synchronous `expect` to an asynchronous polling one using `expect.poll`."),
        text("The following method will poll given function until it returns HTTP status 200:"),
        js([
          "await expect.poll(async () => {",
          "  const response = await page.request.get('https://api.example.com');",
          "  return response.status();",
          "}, {",
          "  // Custom expect message for reporting, optional.",
          "  message: 'make sure API eventually succeeds',",
          "  // Poll for 10 seconds; defaults to 5 seconds. Pass 0 to disable timeout.",
          "  timeout: 10000,",
          "}).toBe(200);"
        ]),
        text("You can also specify custom polling intervals:"),
        js([
          "await expect.poll(async () => {",
          "  const response = await page.request.get('https://api.example.com');",
          "  return response.status();",
          "}, {",
          "  // Probe, wait 1s, probe, wait 2s, probe, wait 10s, probe, wait 10s, probe",
          "  // ... Defaults to [100, 250, 500, 1000].",
          "  intervals: [1_000, 2_000, 10_000],",
          "  timeout: 60_000",
          "}).toBe(200);"
        ]),
        text(
          "You can combine `expect.soft` with `expect.poll` to perform soft assertions in polling logic. This allows " <>
            "the test to continue even if the assertion inside poll fails."
        ),
        js([
          "await expect.soft.poll(async () => {",
          "  const response = await page.request.get('https://api.example.com');",
          "  return response.status();",
          "}).toBe(200);"
        ]),
        text(
          "In Elixir, the jest matcher is an `assertion` of the value, as Elixir's generic assertions are ExUnit's. " <>
            "`callback` raising fails the poll at once, as upstream's; the assertion raising is retried, and its last " <>
            "error is in the timeout's message. Both run in the calling process. Negate in the assertion " <>
            "(`&refute(&1 == 200)`): a negated receiver raises `ArgumentError`."
        )
      ],
      "matcher" => %{"name" => "poll", "isNot" => false, "receivers" => ["Function"], "poll" => true}
    }
  end

  defp retry_options(props),
    do: %{"name" => "options", "required" => false, "type" => %{"name" => "Object", "properties" => props}}

  defp intervals_option do
    %{
      "name" => "intervals",
      "required" => false,
      "type" => %{"name" => "Array", "templates" => [%{"name" => "int"}]},
      "spec" => [
        text(
          "Probe, wait 1s, probe, wait 2s, probe, wait 10s, probe, wait 10s, probe: `[1_000, 2_000, 10_000]`. " <>
            "Defaults to `[100, 250, 500, 1000]`."
        )
      ]
    }
  end

  defp text(text), do: %{"type" => "text", "text" => text}
  defp js(lines), do: %{"type" => "code", "codeLang" => "js", "lines" => lines}

  # `expect(x).not.toHaveText(...)`: Python's `not_to_have_text`.
  defp not_matcher(member) do
    name = "not" <> String.capitalize(String.first(member["alias"])) <> String.slice(member["alias"], 1..-1//1)
    arity = 1 + length(member["args"])

    Map.merge(member, %{
      "name" => name,
      "alias" => name,
      "spec" => [
        %{
          "type" => "text",
          "text" =>
            "The opposite of `#{Macro.underscore(member["alias"])}/#{arity}`: `expect(x).not.#{member["alias"]}(...)` in JS."
        }
      ],
      # The opposite has no value (`toPass`'s is the passing attempt's).
      "type" => %{"name" => "void"},
      "matcher" => %{member["matcher"] | "isNot" => true}
    })
  end

  # Python's `expect_*` members of `class_name`, by JS name.
  defp expect_members(python, class_name) do
    with %{} = class <- Enum.find(python, &(&1["name"] == class_name)) do
      for m <- class["members"], m["kind"] == "method", String.starts_with?(m["alias"], "expect_"), do: m
    end || []
  end

  # `optionsOrPredicate`: one `options` argument whose place a function also takes (`"function"`).
  defp options_or_function(member) do
    case Enum.split_with(member["args"], &options_or?/1) do
      {[], _} ->
        member

      {[%{"name" => "optionsOr" <> fun} = union], args} ->
        {options, positional} = Enum.split_with(args, &(&1["name"] == "options"))
        %{"properties" => object} = Enum.find(union["type"]["union"], &(&1["name"] == "Object"))
        own = for %{"type" => %{"properties" => props}} <- options, p <- props, do: p
        # An option of both keeps the options' docs.
        props =
          for p <- Enum.uniq_by(object ++ own, & &1["name"]),
              do: Map.put(Enum.find(own, p, &(&1["name"] == p["name"])), "required", false)

        options = List.first(options) || %{union | "name" => "options", "alias" => "options"}
        {first, rest} = String.split_at(fun, 1)

        options =
          Map.merge(options, %{
            "type" => %{"name" => "Object", "properties" => props},
            "function" => String.downcase(first) <> rest
          })

        %{member | "args" => positional ++ [options]}
    end
  end

  defp options_or?(%{"name" => "optionsOr" <> _, "type" => %{"union" => union}}),
    do: Enum.map(union, & &1["name"]) |> Enum.sort() == ["Object", "function"]

  defp options_or?(_arg), do: false

  defp wait(member, expects) do
    case Enum.find(expects, &(&1["name"] == member["name"])) do
      nil -> member
      expect -> Map.put(member, "promise", expect["alias"])
    end
  end

  # Python's arguments, with the JS-only options of the JS member (`signal`), which also take its
  # function in their place (`"function"`).
  defp js_options(args, js_args) do
    js_options = Enum.find(js_args, &(&1["name"] == "options")) || %{}
    js_props = get_in(js_options, ["type", "properties"]) || []
    Enum.map(args, &add_missing_options(&1, js_props, Map.take(js_options, ["function"])))
  end

  defp add_missing_options(%{"name" => "options"} = arg, props, function) do
    names = for p <- arg["type"]["properties"], do: p["name"]

    arg
    |> update_in(["type", "properties"], &(&1 ++ Enum.reject(props, fn p -> p["name"] in names end)))
    |> Map.merge(function)
  end

  defp add_missing_options(arg, _props, _function), do: arg

  # `expect_popup(page, action, options)`: starts the JS member (or `waitForEvent(event)`), runs `action`.
  defp callback(expect, class, members) do
    key = "#{class["name"]}.#{expect["name"]}"

    {call, event, type, js} =
      case Enum.find(members, &(&1["name"] == expect["name"])) do
        %{} = js ->
          {js["alias"], nil, js["type"], js}

        nil ->
          {"waitForEvent", Map.fetch!(@callback_events, key), hd(expect["type"]["templates"]),
           Enum.find(members, &(&1["name"] == "waitForEvent"))}
      end

    Map.merge(expect, %{
      "callback" => %{"call" => call, "event" => event},
      "type" => type,
      "args" => js_options(expect["args"], js["args"])
    })
  end

  # `removeAllListeners(type)`: `type` is the event (`on(event, listener)`).
  defp event_type(%{"name" => "removeAllListeners"} = member) do
    args = for arg <- member["args"], do: if(arg["name"] == "type", do: %{arg | "name" => "event"}, else: arg)
    %{member | "args" => args}
  end

  defp event_type(member), do: member

  defp extra_options(member, key) do
    case @extra_options[key] do
      nil ->
        member

      names ->
        %{
          member
          | "args" => Enum.map(member["args"], &add_options(&1, Enum.map(names, fn name -> extra_option(name) end)))
        }
    end
  end

  defp add_options(%{"name" => "options"} = arg, props), do: update_in(arg, ["type", "properties"], &(&1 ++ props))
  defp add_options(arg, _props), do: arg

  defp extra_option("defaultBrowserType" = name) do
    %{
      "name" => name,
      "alias" => name,
      "kind" => "property",
      "langs" => %{},
      "required" => false,
      "since" => "v1.8",
      "type" => %{"expression" => "[string]", "name" => "string"},
      "spec" => [
        %{
          "type" => "text",
          "text" =>
            "Ignored: the browser type of a device descriptor (`Playwright.devices/1`), so one can be passed as options."
        }
      ]
    }
  end

  defp descriptors(member, key) do
    case @descriptors[key] do
      nil ->
        member

      options ->
        text =
          "In Elixir, a descriptor has the snake_case keys of the options (`user_agent:`), as in the Python client: " <>
            "`Browser.new_context(browser, devices[\"iPhone 6\"])`."

        Map.merge(member, %{"options" => options, "spec" => member["spec"] ++ [%{"type" => "text", "text" => text}]})
    end
  end

  defp notes(member, key) do
    case @notes[key] do
      nil -> member
      text -> Map.update!(member, "spec", &(&1 ++ [%{"type" => "text", "text" => text}]))
    end
  end

  defp result_options(member, false), do: member

  defp result_options(%{"type" => %{"properties" => result}} = member, true) do
    text =
      "In Elixir, the options may also be a result of this function (a map with the JS keys), " <>
        "as JS passes one: `create!(credentials, known.rpId, known)`. Its fields that are no options are ignored."

    args = Enum.map(member["args"], &result_arg(&1, result, member["type"]))
    Map.merge(member, %{"args" => args, "spec" => member["spec"] ++ [%{"type" => "text", "text" => text}]})
  end

  # The result's fields that are no options are ignored (`rpId`).
  defp result_arg(%{"name" => "options"} = arg, result, type) do
    names = MapSet.new(arg["type"]["properties"], & &1["name"])
    ignored = for %{"name" => name} <- result, name not in names, do: name
    Map.put(arg, "result", %{"ignored" => ignored, "type" => type})
  end

  defp result_arg(arg, _result, _type), do: arg

  defp storage_state(%{"name" => "storageState", "kind" => "method"} = member),
    do: %{member | "type" => open(member["type"])}

  defp storage_state(member), do: member

  defp select_option(%{"name" => "selectOption", "args" => args} = member),
    do: %{member | "args" => Enum.map(args, &select_option_values/1)}

  defp select_option(member), do: member

  defp select_option_values(%{"name" => "values"} = arg),
    do: update_in(arg, ["type", "union"], fn union -> Enum.map(union, &value_or_label/1) end)

  defp select_option_values(arg), do: arg

  defp any_role(%{"name" => name, "args" => args} = member) when name in ~w(getByRole toHaveRole notToHaveRole),
    do: %{member | "args" => Enum.map(args, &any_role_arg/1)}

  defp any_role(member), do: member

  defp any_role_arg(%{"name" => "role"} = arg) do
    text =
      "In Elixir, a role is an atom of the typespec (`:button`) or a string, also one the typespec " <>
        "lacks (`\"mark\"`): the JS client takes any string."

    arg
    |> update_in(["type", "union"], &(&1 ++ [%{"expression" => "[string]", "name" => "string"}]))
    |> Map.update("spec", [%{"type" => "text", "text" => text}], &(&1 ++ [%{"type" => "text", "text" => text}]))
  end

  defp any_role_arg(arg), do: arg

  defp value_or_label(%{"properties" => properties} = type),
    do: %{type | "properties" => properties ++ [value_or_label_property()]}

  defp value_or_label(%{"templates" => [%{"properties" => _} = item]} = type),
    do: %{type | "templates" => [value_or_label(item)]}

  defp value_or_label(type), do: type

  defp value_or_label_property do
    %{
      "name" => "valueOrLabel",
      "alias" => "valueOrLabel",
      "kind" => "property",
      "langs" => %{},
      "required" => false,
      "since" => "v1.8",
      "type" => %{"expression" => "[string]", "name" => "string"},
      "spec" => [
        %{
          "type" => "text",
          "text" => "Matches by value or label, as a string does. Combines such a match with `index` in one list."
        }
      ]
    }
  end

  # An open object in an argument or option (`cookies`, `storageState`): `"protocol"`, the protocol
  # params and field whose keys the facade checks (`@protocol_params`).
  defp protocol(member, name) do
    %{member | "args" => Enum.map(member["args"], &protocol_arg(&1, name))}
  end

  defp protocol_arg(%{"name" => "options", "type" => %{"properties" => props} = type} = arg, name),
    do: %{arg | "type" => %{type | "properties" => Enum.map(props, &protocol_arg(&1, name))}}

  defp protocol_arg(%{"name" => field, "type" => type} = arg, name) when field in ~w(cookies storageState),
    do: %{arg | "type" => Map.put(type, "protocol", protocol_params!(name, String.to_atom(field)))}

  defp protocol_arg(arg, _name), do: arg

  defp protocol_params!(name, field) do
    {params, unchecked} =
      case @protocol_params[name] do
        nil -> Mix.raise("ApiRules: #{name} takes an open #{field}, add its params to @protocol_params")
        {params, unchecked} -> {params, unchecked}
        params -> {params, []}
      end

    case Playwright.Protocol.Validator.scheme(params) do
      {:object, fields} ->
        if !Keyword.has_key?(fields, field),
          do: Mix.raise("ApiRules: #{params} has no #{field} (@protocol_params, #{name})")

      _ ->
        Mix.raise("ApiRules: no protocol params #{params} (@protocol_params, #{name})")
    end

    protocol_object!(name, params, field, unchecked)
  end

  # Anything else (a scheme that resolves to `nil`) would turn the key check off.
  defp protocol_object!(name, params, field, unchecked) do
    case Playwright.Runtime.ProtocolType.of(params, field, unchecked) do
      {:protocol, _atoms, _strings} -> {params, field, unchecked}
      {:array, {:protocol, _atoms, _strings}} -> {params, field, unchecked}
      type -> Mix.raise("ApiRules: #{params}.#{field} is no object or list of objects: #{inspect(type)} (#{name})")
    end
  end

  # Nested objects too (an origin has `indexedDB`).
  defp open(%{"union" => union} = type) when is_list(union), do: %{type | "union" => Enum.map(union, &open/1)}
  defp open(%{"name" => "Array", "templates" => [item]} = type), do: %{type | "templates" => [open(item)]}

  defp open(%{"properties" => props} = type) when is_list(props),
    do: Map.merge(type, %{"open" => true, "properties" => Enum.map(props, &%{&1 | "type" => open(&1["type"])})})

  defp open(type), do: type

  defp member(member, drop_options?) do
    args =
      for arg <- member["args"],
          keep?(arg["type"]),
          not (drop_options? and arg["name"] == "options"),
          do: arg |> duration(member["name"]) |> expression() |> route_handler() |> property()

    %{
      member
      | "args" => args,
        "type" => if(member["kind"] == "property", do: type_of(member["type"]), else: member["type"])
    }
  end

  defp expression(%{"name" => name, "type" => %{"union" => union} = type} = arg)
       when name in ["expression", "script"] and is_list(union) do
    case Enum.reject(union, &(&1["name"] == "function")) do
      [single] -> %{arg | "type" => single}
      rest -> %{arg | "type" => %{type | "union" => rest}}
    end
  end

  defp expression(arg), do: arg

  # `handler: function(Route, Request)`: a 1-arity function (the route) is accepted too.
  defp route_handler(%{"name" => "handler", "type" => %{"name" => "function", "args" => [route, _]} = type} = arg)
       when route == %{"name" => "Route"},
       do: %{arg | "type" => %{"name" => "", "union" => [%{type | "args" => [route]}, type]}}

  defp route_handler(arg), do: arg

  # A positional `timeout` is how long to wait (`waitForTimeout`, `0` is no wait), unless it is
  # a default timeout. Unlisted, a new one rejects `:infinity` rather than turning it into `0`.
  defp duration(%{"name" => "timeout"} = arg, member) when member not in @timeout_args,
    do: Map.put(arg, "duration", true)

  defp duration(arg, _member), do: arg

  defp property(%{"duration" => true} = property), do: type(property)

  # An ignored `timeout` (`isHidden`): upstream's deprecation text, not the Elixir timeout note.
  defp property(%{"name" => "timeout", "deprecated" => text} = property) when is_binary(text),
    do: type(%{property | "spec" => [%{"type" => "text", "text" => text}]})

  defp property(%{"name" => "timeout"} = property),
    do: Map.update(property, "spec", [], &(&1 ++ [%{"type" => "text", "text" => @timeout_doc}])) |> type()

  defp property(%{"name" => "signal", "type" => %{"name" => "AbortSignal"}} = property),
    do: Map.update(property, "spec", [], &(&1 ++ [%{"type" => "text", "text" => @signal_doc}])) |> type()

  # `errors: { TimeoutError: typeof TimeoutError }`: the exception module.
  defp property(%{"name" => name, "type" => %{"name" => "function"}} = property) when name in @exception_classes,
    do: %{property | "type" => %{"name" => "typeof", "templates" => [%{"name" => name}]}}

  defp property(%{"name" => "storageState", "type" => type} = property), do: type(%{property | "type" => open(type)})
  defp property(%{"name" => "cookies", "type" => type} = property), do: type(%{property | "type" => open(type)})
  defp property(property), do: type(property)

  defp type(%{"type" => type} = property) when is_map(type), do: %{property | "type" => type_of(type)}
  defp type(property), do: property

  defp type_of(%{"properties" => props} = type) when is_list(props),
    do: %{type | "properties" => for(p <- props, keep?(p["type"]), do: property(p))}

  # `url: string|RegExp|URLPattern|function`: no URLPattern in Elixir.
  defp type_of(%{"union" => union} = type) when is_list(union),
    do: %{type | "union" => for(t <- union, keep?(t), do: type_of(t))}

  defp type_of(type), do: type

  # `name(receiver, ..., value \\ nil, options \\ [])` called as `name(receiver, ..., options)`: the
  # optional argument before the options, if no value of it is a keyword list or plain map.
  defp or_options(%{"args" => args} = member, class_names) do
    case Enum.split(args, -2) do
      {head, [%{"required" => false} = arg, %{"name" => "options"} = options]} ->
        if scalar?(arg["type"], class_names),
          do: %{member | "args" => head ++ [Map.put(arg, "orOptions", true), options]},
          else: member

      _ ->
        member
    end
  end

  @scalars ~w(string RegExp boolean int long float number null undefined)

  defp scalar?(%{"union" => union}, class_names) when is_list(union), do: Enum.all?(union, &scalar?(&1, class_names))

  defp scalar?(%{"name" => name}, class_names),
    do: name in @scalars or String.starts_with?(name, "\"") or MapSet.member?(class_names, name)

  defp scalar?(_type, _class_names), do: false

  # A type that is (only) a dropped class.
  defp keep?(%{"name" => name}) when name in @dropped_classes, do: false
  defp keep?(_type), do: true
end
