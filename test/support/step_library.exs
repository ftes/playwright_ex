defmodule Playwright.StepLibrary do
  # A library's helpers on `Playwright.Test.step/3`, for `Playwright.Test.StepsTest`. An `.exs`, so
  # its module is no `:playwright` module (the stack filters drop those), as a dependency's isn't.
  @moduledoc false

  alias Playwright.Expect
  alias Playwright.Test

  require Test

  def assert_text_do(locator, text) do
    Test.step "assert text do", box: true do
      Expect.to_have_text!(locator, text, timeout: 1)
    end
  end

  def assert_text_fn(locator, text) do
    Test.step("assert text fn", fn -> Expect.to_have_text!(locator, text, timeout: 1) end, box: true)
  end

  def boxed_at(location) do
    Test.step "boxed at", box: true, location: location do
      :ok
    end
  end

  def unboxed_do do
    Test.step "unboxed do", box: false do
      :ok
    end
  end
end

defmodule Playwright.RegisteredStepLibrary do
  # A wrapper library's helper, as `Playwright.StepLibrary`'s, of an app that
  # `Playwright.Test.add_library_apps/1` marks as a library (`Playwright.Test.StepsTest`).
  @moduledoc false

  alias Playwright.Expect
  alias Playwright.Page
  alias Playwright.Test

  require Test

  def set_and_assert(page, text) do
    Test.step "set and assert", box: true do
      Page.set_content!(page, "<div>#{text}</div>")
      Expect.to_have_text!(Page.locator(page, "div"), text)
    end
  end

  def set_and_assert_fn(page, text) do
    Test.step("set and assert fn", fn ->
      Page.set_content!(page, "<div>#{text}</div>")
      Expect.to_have_text!(Page.locator(page, "div"), text)
    end)
  end

  def set_and_assert_do(page, text) do
    Test.step "set and assert do" do
      Page.set_content!(page, "<div>#{text}</div>")
      Expect.to_have_text!(Page.locator(page, "div"), text)
    end
  end

  # A missing snapshot written: the test's soft error. Not a tail call, so this frame stays.
  def write_snapshot(page, path) do
    :ok = Expect.to_match_aria_snapshot(page, path: path)
    :ok
  end
end
