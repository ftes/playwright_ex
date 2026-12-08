defmodule Playwright.Test.Assertions do
  @moduledoc """
  ExUnit's `assert/1,2` and `refute/1,2`, each also recorded as an `expect` step of the running
  test, as upstream's `expect(value).toBe(...)` is (`Expect "assert"`). Elixir only: upstream's
  assertions are its matchers.

  `use Playwright.Test` imports them in place of `ExUnit.Assertions`' (with `assert_steps:
  false`, ExUnit's own). A helper module opts in with

      import ExUnit.Assertions, except: [assert: 1, assert: 2, refute: 1, refute: 2]
      import Playwright.Test.Assertions

  (the first line only if it imports `ExUnit.Assertions`). A library with its own `assert/2`
  excludes exactly the arities it defines (`import Playwright.Test.Assertions, except: [assert:
  2]`). ExUnit's `refute match?(...)` calls an unqualified `refute(value, expr: ..., ...)`, so a
  library's own `refute/2` takes that form too (delegating it to `refute/2` here). It can tell
  whether a module has these from `Playwright.Test.Assertions` in `__CALLER__.macros`. See "Assertions" in
  `Playwright.Test`.
  """

  alias Playwright.Runtime.Zones
  alias Playwright.Test.TestInfo
  alias Playwright.Test.TestTracing

  @assertion_titles Map.new(
                      [:assert, :refute],
                      &{&1, "Expect #{Playwright.Isomorphic.StringUtils.escape_with_quotes(to_string(&1), "\"")}"}
                    )

  @doc """
  `ExUnit.Assertions.assert/1`, also a step of the running test (`category: 'expect'`), as
  upstream's `expect(value).toBe(...)` is: `Expect "assert"`, with the expression as its
  subtitle and its `expression` param. It expands to ExUnit's `assert`, then records the step,
  so the assertion binds and fails as ExUnit's (see "Assertions" in `Playwright.Test`).
  """
  defmacro assert(assertion), do: plain_assertion_ast(:assert, assertion, __CALLER__)

  @doc """
  `ExUnit.Assertions.assert/2`, also a step of the running test, titled by the `message`, as
  upstream's `expect(value, message)` is. See `assert/1`.
  """
  defmacro assert(value, message), do: assertion_ast(:assert, value, message)

  @doc "`ExUnit.Assertions.refute/1`, also a step of the running test: `Expect \"refute\"`. See `assert/1`."
  defmacro refute(assertion), do: plain_assertion_ast(:refute, assertion, __CALLER__)

  @doc "`ExUnit.Assertions.refute/2`, also a step of the running test, titled by the `message`. See `assert/1`."
  defmacro refute(value, message), do: assertion_ast(:refute, value, message)

  # Elixir only: ExUnit's macro as it is (no `fn` or `try` around it, which would scope its
  # bindings), then the passed assertion's step. A failed one is recorded where its error is
  # caught (`__assertion_error__/2`). The step's `expected`, as upstream's `toEqual(expected)`, is
  # the value ExUnit's expansion binds to its `right` (of `left == right` and the other operators,
  # `pattern = right`, `match?(pattern, right)`): this expands ExUnit's macro once, here, and
  # reads that variable after it (`right_var/1`), so nothing is evaluated twice and ExUnit's
  # code is unchanged; an expansion that binds none (a truthy `assert x`) records none.
  defp plain_assertion_ast(kind, assertion, caller) do
    code = __code_string__(assertion)
    {:ok, env} = Macro.Env.define_require(caller, [], ExUnit.Assertions)
    expansion = Macro.expand_once(quote(do: ExUnit.Assertions.unquote(kind)(unquote(assertion))), env)

    quote do
      value = unquote(expansion)
      Playwright.Test.Assertions.__assertion__(unquote(kind), unquote(code), nil, nil, unquote(right_var(expansion)))
      value
    end
  end

  # Elixir only: the assertion's source, a capture's argument as written (`&1`, not its variable,
  # `_&`), as in `Expect.poll!(fn, &assert(&1 == 2))`. A failed one's `expr` has no metadata (no
  # `capture:` index): it keeps ExUnit's `_&`.
  @doc false
  def __code_string__(quoted) do
    quoted
    |> Macro.prewalk(fn
      {:"_&", meta, :elixir_fn} = var -> if index = meta[:capture], do: {:&, [], [index]}, else: var
      node -> node
    end)
    |> Macro.to_string()
  end

  # The `right` ExUnit's expansion binds in the caller's scope: `right = ...` at the top of its
  # block, or of the block `refute` negates (`!`, whose argument's bindings stay bound). That
  # variable itself, with its hygiene counter, as `Macro.var(:right, ExUnit.Assertions)` is
  # another; `nil` for any other expansion (also a future ExUnit's that binds it otherwise).
  defp right_var({:__block__, _meta, exprs}) do
    Enum.find_value(exprs, fn
      {:=, _, [{:right, _, ExUnit.Assertions} = var, _value]} -> var
      _expr -> nil
    end)
  end

  defp right_var({:!, _meta, [expansion]}), do: right_var(expansion)
  defp right_var(_expansion), do: nil

  # ExUnit's own options (its `refute match?(...)` calls an unquoted `refute/2` with them, which
  # resolves to this one): ExUnit's function, as the assertion that expands to it is the step.
  defp assertion_ast(kind, value, opts) when is_list(opts) and opts != [] do
    if Keyword.keyword?(opts) and Keyword.has_key?(opts, :expr) do
      quote do
        require ExUnit.Assertions
        ExUnit.Assertions.unquote(kind)(unquote(value), unquote(opts))
      end
    else
      message_assertion_ast(kind, value, opts)
    end
  end

  defp assertion_ast(kind, value, message), do: message_assertion_ast(kind, value, message)

  # ExUnit's `assert/2` and `refute/2` are functions: their arguments are evaluated first, so
  # a `try` around the call alone binds nothing and keeps its stacktrace. A failure is recorded
  # there, also when the test rescues it.
  defp message_assertion_ast(kind, value, message) do
    code = __code_string__(value)

    quote do
      require ExUnit.Assertions
      value = unquote(value)
      message = unquote(message)

      result =
        try do
          ExUnit.Assertions.unquote(kind)(value, message)
        catch
          class, reason ->
            error = {class, reason, __STACKTRACE__}
            Playwright.Test.Assertions.__assertion__(unquote(kind), unquote(code), message, error, nil)
            :erlang.raise(class, reason, __STACKTRACE__)
        end

      Playwright.Test.Assertions.__assertion__(unquote(kind), unquote(code), message, nil, nil)
      result
    end
  end

  @doc false
  # The step of an `assert` or `refute` (`kind`) of `code` with `message`: passed, or failed
  # with `error` (`{kind, reason, stacktrace}`), with its `expected`. The shape of
  # `Playwright.Matchers.Expect.call_matcher_as_step/6`'s: none outside a test, and none in the
  # module's `setup_all`, where `Playwright.Test.step/3` records nowhere, nor in a test of a module
  # with `assert_steps: false` (a helper's assertion there).
  def __assertion__(kind, code, message, error, expected) do
    with %{} = test_info <- current_test_info(),
         true <- Map.get(test_info, :assert_steps, true) do
      stack = if error, do: elem(error, 2), else: TestInfo.capture_raw_stack()
      add_assertion_step(test_info, kind, code, message, stack, error, expected)
    end

    :ok
  end

  # The running test: in a matcher's callback (a `to_pass` or `poll` attempt) the one the matcher
  # call found (`Playwright.Matchers.Expect.expect_config/1`'s), else looked up.
  defp current_test_info do
    case Zones.data(:expectTestInfo) do
      {test_info} -> test_info
      nil -> TestInfo.current()
    end
  end

  @doc false
  # Elixir only: the step of a failed `assert/1` or `refute/1`, which ExUnit's macro raises with
  # no `try` around it: recorded where the error ends, the catch of the test's body
  # (`Playwright.Test.__failed__/3`) or of a `to_pass` attempt (the `toPass` step's), so once, at
  # that level (not in the step it failed in, which fails with it). Its `ExUnit.AssertionError`
  # has the expression, its stacktrace the location, its `right` the `expected`; also when a
  # helper module without the import asserted. `assert/2`'s error has no expression: its own `try`
  # recorded it. `assert_receive` and the others aren't steps. Returns whether it is such an error.
  def __assertion_error__(test_info, error)

  def __assertion_error__(
        test_info,
        {:error, %ExUnit.AssertionError{expr: {kind, _, [expr]}} = reason, stacktrace} = error
      )
      when kind in [:assert, :refute] and is_map(test_info) do
    # None in a module with `assert_steps: false`.
    if Map.get(test_info, :assert_steps, true),
      do: add_assertion_step(test_info, kind, __code_string__(expr), nil, stacktrace, error, expected(expr, reason))

    true
  end

  def __assertion_error__(_test_info, _error), do: false

  # ExUnit's operators that fail for both sides being exactly equal (its `translate_assertion/3`).
  @equality_operators [:<, :>, :!==, :!=, :<=, :>=, :===, :==, :=~]

  # A failed assertion's `expected`: its error's `right`, or of a comparison ExUnit failed for
  # both sides being exactly equal (`assert a != b`, no `right`), its `left`; else none.
  defp expected(expr, %{left: left, right: right}) do
    no_value = ExUnit.AssertionError.no_value()

    cond do
      right != no_value -> right
      match?({operator, _, [_, _]} when operator in @equality_operators, expr) and left != no_value -> left
      true -> nil
    end
  end

  # `callMatcherAsStep`'s step: its title is the message, else `Expect "assert"` (its
  # `escapeWithQuotes` at compile time, which costs more at run time than the step).
  defp add_assertion_step(test_info, kind, code, message, stacktrace, error, expected) do
    title = if is_binary(message) and message != "", do: message, else: @assertion_titles[kind]
    params = %{expression: code}
    # `if (args[0]) params.expected = args[0]`, its preview bounded (`TestTracing.bounded_preview/1`).
    params =
      if Playwright.Client.ClientHelper.truthy(expected),
        do: Map.put(params, :expected, TestTracing.bounded_preview(expected)),
        else: params

    step =
      TestInfo._add_step(test_info, %{
        category: "expect",
        title: title,
        subtitle: code,
        stack: TestInfo.stack_frames(TestInfo.filtered_stack_trace(stacktrace)),
        params: params
      })

    TestInfo.step_complete(step, if(error, do: %{error: error}, else: %{}))
  end
end
