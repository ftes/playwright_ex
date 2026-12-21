# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Client.BrowserType do
  @upstream "packages/playwright-core/src/client/browserType.ts"
  @moduledoc "Port of `#{@upstream}`."
  use Playwright.Client.ChannelOwner, struct: Playwright.BrowserType

  alias Playwright.Client.Browser
  alias Playwright.Client.BrowserContext
  alias Playwright.Client.ClientHelper
  alias Playwright.Client.ClientInstrumentation
  alias Playwright.Client.Connect
  alias Playwright.Client.Selectors
  alias Playwright.Isomorphic.Headers
  alias Playwright.Utils.Ascii

  def new(parent, type, guid, initializer) do
    this = ChannelOwner.new(__MODULE__, parent, type, guid, initializer)
    put(this, :_contexts, [])
    this
  end

  def from(browser_type) do
    browser_type
  end

  def executable_path(this) do
    if !get(this, :_initializer)[:executablePath], do: raise("Browser is not supported on current platform")
    get(this, :_initializer).executablePath
  end

  def name(this) do
    get(this, :_initializer).name
  end

  @api_call %{}
  def launch(this, options \\ %{}) do
    if options[:userDataDir],
      do:
        raise(
          "userDataDir option is not supported in `browserType.launch`. Use `browserType.launchPersistentContext` instead"
        )

    if options[:port], do: raise("Cannot specify a port without launching as a server.")

    logger = options[:logger] || (get(get(this, :_playwright), :_defaultLaunchOptions) || %{})[:logger]
    options = Map.merge(get(get(this, :_playwright), :_defaultLaunchOptions) || %{}, options)
    options = if options[:tracesDir], do: Map.put(options, :tracesDir, Path.expand(options.tracesDir)), else: options
    launch_options = to_launch_params(options)

    # Elixir only: `_set_creator/1`, the calling process is the browser's creator (here and below).
    browser =
      ChannelOwner._set_creator(
        Browser.from(
          channel_call(
            this,
            :launch,
            launch_options,
            TimeoutSettings.launch_timeout(TimeoutSettings.new(nil), options)
          ).browser
        )
      )

    Browser._connect_to_browser_type(browser, this, options, logger)
    browser
  end

  # launchServer  -- not ported: BrowserServer (architecture: Generated facade)

  @api_call %{}
  def launch_persistent_context(this, user_data_dir, options \\ %{}) do
    if options[:port], do: raise("Cannot specify a port without launching as a server.")

    options =
      Selectors._with_selector_options(
        get(get(this, :_playwright), :selectors),
        Map.merge(get(get(this, :_playwright), :_defaultLaunchOptions) || %{}, options)
      )

    options = if options[:tracesDir], do: Map.put(options, :tracesDir, Path.expand(options.tracesDir)), else: options
    options = ClientInstrumentation.run_before_create_browser_context(get(this, :_instrumentation), options)

    logger = options[:logger] || (get(get(this, :_playwright), :_defaultLaunchOptions) || %{})[:logger]
    context_params = BrowserContext.prepare_browser_context_params(options)

    persistent_params =
      Map.merge(context_params, %{
        ignoreDefaultArgs: if(is_list(options[:ignoreDefaultArgs]), do: options[:ignoreDefaultArgs]),
        ignoreAllDefaultArgs: !!options[:ignoreDefaultArgs] and !is_list(options[:ignoreDefaultArgs]),
        env: if(options[:env], do: ClientHelper.env_object_to_array(options[:env])),
        channel: options[:channel],
        userDataDir:
          if(Path.type(user_data_dir) == :absolute or user_data_dir == "",
            do: user_data_dir,
            else: Path.expand(user_data_dir)
          )
      })

    # The statements up to the next await run on reply, before the context's events
    # (`channel_call/5`): its close reads the browser type.
    result =
      channel_call(
        this,
        :launchPersistentContext,
        persistent_params,
        TimeoutSettings.launch_timeout(TimeoutSettings.new(nil), options),
        fn result ->
          browser = Browser.from(result.browser)
          Browser._connect_to_browser_type(browser, this, options, logger)
        end
      )

    ChannelOwner._set_creator(Browser.from(result.browser))
    context = ChannelOwner._set_creator(BrowserContext.from(result.context))
    BrowserContext._initialize_har_from_options(context, options[:recordHar])
    ClientInstrumentation.run_after_create_browser_context(get(this, :_instrumentation), context)
    context
  end

  @api_call %{}
  def connect(this, options_or_endpoint, options \\ %{}) do
    if is_binary(options_or_endpoint) do
      _connect(this, Map.put(options, :endpoint, options_or_endpoint))
    else
      if !options_or_endpoint[:wsEndpoint], do: raise("options.wsEndpoint is required")
      _connect(this, Map.put(options_or_endpoint, :endpoint, options_or_endpoint.wsEndpoint))
    end
  end

  def _connect(this, params) do
    {launch_options, connect_params} = Map.pop(params, :launchOptions)

    connect_params =
      if launch_options do
        Map.put(
          connect_params,
          :headers,
          Map.merge(
            %{"x-playwright-launch-options" => Ascii.json_stringify_force_ascii(to_launch_params(launch_options))},
            connect_params[:headers] || %{}
          )
        )
      else
        connect_params
      end

    browser =
      ChannelOwner._set_creator(
        Connect.connect_to_browser(get(this, :_playwright), Map.merge(%{browserName: name(this)}, connect_params))
      )

    Browser._connect_to_browser_type(browser, this, %{}, nil)
    browser
  end

  def connect_over_cdp(this, overloaded, options \\ %{}) do
    {endpoint_url, params} =
      if is_binary(overloaded) do
        {overloaded, options}
      else
        # else if (isConnectionTransport(overloaded)) { ... }  -- not ported: connectOverCDP(transport) (out of scope)
        endpoint_url =
          if Map.has_key?(overloaded, :endpointURL), do: overloaded.endpointURL, else: overloaded[:wsEndpoint]

        if !endpoint_url, do: raise("Cannot connect over CDP without wsEndpoint.")
        {endpoint_url, overloaded}
      end

    # `endpointURL && ...`: always set here (no transport branch).
    if name(this) != "chromium" && name(this) != "webkit",
      do: raise("Connecting over CDP is only supported in Chromium and WebKit.")

    # `_browserFromConnectResult` up to its first await runs on reply, before the contexts'
    # events (`channel_call/5`): their close reads the browser type.
    result =
      channel_call(
        this,
        :connectOverCDP,
        Selectors._with_selector_options(get(get(this, :_playwright), :selectors), %{
          endpointURL: endpoint_url,
          # transport: transport as any,  -- not ported: connectOverCDP(transport)
          headers: if(params[:headers], do: Headers.headers_object_to_array(params.headers)),
          slowMo: params[:slowMo],
          isLocal: params[:isLocal],
          noDefaults: params[:noDefaults],
          isWebView: params[:isWebView],
          maxPageAttachTime: params[:maxPageAttachTime],
          artifactsDir: params[:artifactsDir]
        }),
        TimeoutSettings.timeout(TimeoutSettings.new(nil), params),
        fn result -> Browser._connect_to_browser_type(Browser.from(result.browser), this, %{}, nil) end
      )

    ChannelOwner._set_creator(_browser_from_connect_result(this, result))
  end

  defp _browser_from_connect_result(this, result) do
    browser = Browser.from(result.browser)
    # browser._connectToBrowserType(this, {}, undefined);  -- in connect_over_cdp's `on_reply`

    if result[:defaultContext],
      do:
        ClientInstrumentation.run_after_create_browser_context(
          get(this, :_instrumentation),
          BrowserContext.from(result.defaultContext)
        )

    browser
  end

  defp to_launch_params(options) do
    Map.merge(options, %{
      ignoreDefaultArgs: if(is_list(options[:ignoreDefaultArgs]), do: options[:ignoreDefaultArgs]),
      ignoreAllDefaultArgs: !!options[:ignoreDefaultArgs] and !is_list(options[:ignoreDefaultArgs]),
      env: if(options[:env], do: ClientHelper.env_object_to_array(options[:env]))
    })
  end

  # isConnectionTransport  -- not ported: connectOverCDP(transport) (architecture: Generated facade)
end
