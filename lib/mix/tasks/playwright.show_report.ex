defmodule Mix.Tasks.Playwright.ShowReport do
  @shortdoc "Serves an HTML report of Playwright.Test.HTMLFormatter and opens it"
  @moduledoc """
  Usage: `mix playwright.show_report [REPORT] [--host HOST] [--port PORT]`

  Playwright Test's `npx playwright show-report`: serves the HTML report of
  `Playwright.Test.HTMLFormatter` in `REPORT` (a folder, or a `.zip` of one; by default
  `PLAYWRIGHT_HTML_OUTPUT_DIR`, else `playwright-report`) on `HOST` (`localhost`) and `PORT`
  (`9323` if free, else any), and opens it in the browser. Its trace links need it served over
  HTTP. Serves until you press Ctrl+C.
  """
  use Mix.Task

  @impl true
  def run(argv) do
    {opts, args} = OptionParser.parse!(argv, strict: [host: :string, port: :integer])
    Mix.ensure_application!(:inets)
    alias Playwright.Test.HTMLFormatter

    folder =
      try do
        HTMLFormatter.resolve_report_folder(List.first(args) || HTMLFormatter.standalone_default_folder())
      rescue
        error in RuntimeError -> Mix.raise(error.message)
      end

    HTMLFormatter.show_html_report(folder, opts[:host], opts[:port])
  end
end
