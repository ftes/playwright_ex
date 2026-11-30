defmodule Playwright.Test.ServerTrace.LoggerHandler do
  @moduledoc false
  # Elixir only: the `:logger` handler that puts the log events of the processes of a traced test
  # (`Playwright.Test.ServerTrace`: adopted ones and their `$callers`' children) into its trace.
  # `Playwright.Test.Pool` adds it when it starts and removes it when it stops.
  #
  # It runs in the process that logs, for every event the primary level lets through, so it
  # returns at once for a process that belongs to no test (`ServerTrace.recorder/0`). It formats
  # the event as the console does (the `:default` handler's formatter, as it was when the pool
  # started), so a trace's lines read as the console's. It only reads events: `capture_log` and
  # the other handlers see them as before.

  alias Playwright.Test.ServerTrace

  @id :playwright_test_server_trace

  @doc "Adds the handler (again after a restart: the old one is replaced)."
  def add do
    _ = :logger.remove_handler(@id)
    :logger.add_handler(@id, __MODULE__, %{level: :all, formatter: formatter(:logger.get_handler_config(:default))})
  end

  @doc "Removes the handler."
  def remove do
    _ = :logger.remove_handler(@id)
    :ok
  end

  @doc false
  # The formatter of the `:default` handler's config (`:logger.get_handler_config/1`), whichever
  # module (`Logger.Formatter`, `:logger_formatter`, the app's own), or Elixir's console format
  # without one.
  def formatter({:ok, %{formatter: {module, _config} = formatter}}) when is_atom(module), do: formatter
  def formatter(_default_handler_config), do: Logger.Formatter.new()

  # `:logger`'s handler callback. An exception would remove the handler: none escapes.
  @doc false
  def log(%{level: level, meta: meta} = event, %{formatter: {module, config}}) do
    case ServerTrace.recorder() do
      nil ->
        :ok

      recorder ->
        text = event |> module.format(config) |> IO.chardata_to_string() |> String.trim()
        ServerTrace.log(recorder, level, text, Map.get_lazy(meta, :time, fn -> System.os_time(:microsecond) end))
    end
  catch
    _kind, _reason -> :ok
  end
end
