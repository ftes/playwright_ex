defmodule Playwright.Credo.SharedTempPath do
  use Credo.Check,
    category: :warning,
    base_priority: :high,
    explanations: [
      check: """
      System.unique_integer/1 is unique only within one BEAM VM. Include the OS pid
      when using it to name files or directories under the system temp directory.
      """
    ]

  @impl true
  def run(source_file, params) do
    ctx = Context.build(source_file, params, __MODULE__)
    Credo.Code.prewalk(source_file, &walk/2, ctx).issues
  end

  defp walk({{:., _, [{:__aliases__, _, [:Path]}, :join]}, meta, [root, name]} = ast, ctx) do
    if shared_root?(root) and system_call?(name, :unique_integer) and not system_call?(name, :pid) do
      issue =
        format_issue(ctx,
          message: "Include System.pid() in shared temp paths named with System.unique_integer/1.",
          line_no: meta[:line],
          trigger: "join"
        )

      {ast, put_issue(ctx, issue)}
    else
      {ast, ctx}
    end
  end

  defp walk(ast, ctx), do: {ast, ctx}

  defp shared_root?("/tmp"), do: true
  defp shared_root?({{:., _, [{:__aliases__, _, [:System]}, fun]}, _, []}), do: fun in [:tmp_dir, :tmp_dir!]
  defp shared_root?(_root), do: false

  defp system_call?(ast, fun) do
    Enum.any?(Macro.prewalker(ast), &match?({{:., _, [{:__aliases__, _, [:System]}, ^fun]}, _, _}, &1))
  end
end
