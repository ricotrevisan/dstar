defmodule Dstar.ShippedDocsTest do
  @moduledoc """
  Checks the Markdown that ships in the Hex package against the compiled
  library. People and coding agents read those files as instructions, so a
  function that does not exist or an example that does not compile is a bug.

  For every shipped Markdown file except the changelog and the upgrade guide:

  - `Dstar.Mod.fun/arity`, a `Dstar.Mod.fun(` call and a `Dstar.Mod` name must
    exist. Calls inside an `elixir` block are checked at the arity they are
    called with, pipes included.
  - The README's API tables must list arities that exist.
  - Every `elixir` block must parse.
  - An `elixir` block made only of modules must compile, unless it `use`s a
    module of the reader's app (`use MyAppWeb, :controller`).
  - No `elixir` block may patch a signal to `nil`, which removes the signal
    and leaves the elements bound to it as they were. A call that means to
    remove a signal says so in a comment: see `@removal_marker`.

  - No line may use client syntax from `@not_datastar_1x`, which Datastar 1.x
    does not understand. The cheat sheet may name those forms under its
    "Forms Datastar 1.x ignores" heading, to say what replaces them.

  HEEx and JavaScript are not checked beyond that and the `Dstar.*` names in
  them.
  """
  # Compiles and unloads the modules in the docs, so not beside other tests.
  use ExUnit.Case, async: false

  @moduletag :capture_log

  # The changelog and the upgrade guide name functions that were later removed.
  @history ["CHANGELOG.md", "docs/upgrading-to-1.0.md"]

  # Client syntax that Datastar 1.x does not understand, with what to write
  # instead. Checked on 2026-12-16 against github.com/starfederation/datastar
  # at every tag from v1.0.0 to v1.0.5, and in Chromium with the v1.0.0 and
  # v1.0.5 builds of bundles/datastar.js:
  #
  # - library/src/engine/engine.ts, `parseAttributeKey`: an attribute is
  #   `data-<plugin>:<key>__<modifier>.<tag>`. A hyphen does not start a key, so
  #   `data-on-click` and `data-bind-disabled` name plugins that do not exist,
  #   and `__debounce_300ms` names a modifier that does not exist.
  # - library/src/plugins/attributes: no plugin is named `model`, `for`,
  #   `teleport` or `intersect`. The `on-*` plugins are `on-intersect`,
  #   `on-interval` and `on-signal-patch`; the reference adds `on-raf` and
  #   `on-resize` for Datastar Pro (https://data-star.dev/reference/attributes).
  #   `data-for` exists only in a Rocket template (library/src/rocket/for.ts).
  # - library/src/engine/engine.ts, `genRx`: an expression gets `el` and `evt`,
  #   an action is `@name(`, and `$el` and `$refs` are signals of those names.
  #   Nothing is put on `window`.
  @not_datastar_1x [
    {~r/data-model(?![a-z-])/, "bind with data-bind:name"},
    {~r/data-for(?![a-z-])/, "render the list on the server and patch it as elements"},
    {~r/data-teleport(?![a-z-])/, "there is no equivalent"},
    {~r/data-intersect(?![a-z-])/, "the attribute is data-on-intersect"},
    {~r/data-on-(?!(?:intersect|interval|signal-patch(?:-filter)?|raf|resize)(?![a-z-]))[a-z]+/,
     "an event is a key (data-on:click); on load, use data-init"},
    {~r/data-bind-[a-z-]+/, "set an attribute with data-attr:name, a class with data-class:name"},
    {~r/__(?:debounce|throttle|delay|duration)_\w+/, "a tag follows a dot (__debounce.300ms)"},
    {~r/@\w+@\w*/, "an action is a call, such as @post('/path')"},
    {~r/\$el\b/, "the element is el"},
    {~r/\$refs\b/, "data-ref:name creates the signal $name"},
    {~r/window\.dsDatastar/, "Datastar sets no global"}
  ]
  @ignored_forms_heading "## Forms Datastar 1.x ignores"

  @module ~S"(?<![\w.])(Dstar(?:\.[A-Z]\w*)*)"
  @fun ~S"([a-z_]\w*[?!]?)"
  @arities ~S"/(\d+(?:,\d+)*)"

  test "the package ships its docs" do
    assert "README.md" in shipped_docs()
    assert "usage-rules/skills/use-dstar/SKILL.md" in shipped_docs()
  end

  test "shipped docs name only functions and modules that exist" do
    assert_no_problems(&reference_problems/2)
  end

  test "Elixir examples in shipped docs parse, and call Dstar at an arity that exists" do
    assert_no_problems(&example_problems/2)
  end

  test "module examples in shipped docs compile" do
    assert_no_problems(&compile_problems/2)
  end

  test "Elixir examples in shipped docs do not patch a signal to nil" do
    assert_no_problems(&nil_patch_problems/2)
  end

  test "shipped docs use only client syntax that Datastar 1.x understands" do
    assert_no_problems(&client_syntax_problems/2)
  end

  test "the client syntax check fails on what Datastar 1.x does not understand" do
    doc = """
    <input data-model="name" data-on-focus="@action@clear" data-bind-disabled="$busy">
    <input data-on:input__debounce_300ms="$q = $el.value" data-intersect__once="$refs.q.focus()">
    <template data-for="item in $items"><i data-teleport="body"></i></template>
    window.dsDatastar.signals.q = ''

    <input data-bind:name data-on:input__debounce.300ms="$q = el.value" data-on:focus="@post('/x')">
    <div data-on-intersect__once="$seen = true" data-on-signal-patch-filter="{include: /^q$/}"></div>

    #{@ignored_forms_heading}

    | `data-model="name"` | `data-bind:name` |

    ## Resources

    `$el.focus()`
    """

    assert [
             "drifted.md:1: data-model is not Datastar 1.x: bind with data-bind:name",
             "drifted.md:1: data-on-focus is not Datastar 1.x: an event is a key" <> _,
             "drifted.md:1: @action@clear is not Datastar 1.x: an action is a call" <> _,
             "drifted.md:1: data-bind-disabled is not Datastar 1.x: set an attribute" <> _,
             "drifted.md:2: __debounce_300ms is not Datastar 1.x: a tag follows a dot" <> _,
             "drifted.md:2: $el is not Datastar 1.x: the element is el",
             "drifted.md:2: data-intersect is not Datastar 1.x: the attribute is" <> _,
             "drifted.md:2: $refs is not Datastar 1.x: data-ref:name creates" <> _,
             "drifted.md:3: data-for is not Datastar 1.x: render the list on the server" <> _,
             "drifted.md:3: data-teleport is not Datastar 1.x: there is no equivalent",
             "drifted.md:4: window.dsDatastar is not Datastar 1.x: Datastar sets no global",
             "drifted.md:15: $el is not Datastar 1.x: the element is el"
           ] = client_syntax_problems("drifted.md", doc)
  end

  test "each check fails on a doc that has drifted" do
    doc = """
    Use `Dstar.patch_fragments/2` or `Dstar.start/2` from `Dstar.Nope`.
    <div data-init={Dstar.connect_stream("/x")}>

    | Module | Functions |
    |--------|-----------|
    | `Dstar.SSE` | `start/1`, `finish/1` |

    ```elixir
    conn |> Dstar.patch_signals() |> Dstar.remove_elements(...)
    Dstar.Page.mount(conn, %{})
    ```

    ```elixir
    def broken(conn do
    ```

    ```elixir
    defmodule MyApp.Drifted do
      def call(conn), do: missing(conn)
    end
    ```

    ```elixir
    conn
    |> Dstar.patch_signals(%{error: nil, count: 0})
    |> patch_signals(%{"form" => %{name: nil, email: ""}})

    Dstar.Signals.format_patch(%{error: nil}, only_if_missing: true)
    # Removes the signals: no element reads them.
    Dstar.patch_signals(conn, %{draft: nil, user: %{token: nil}})
    Dstar.patch_signals(conn, %{alert: nil})
    # Clears the alert.
    Dstar.patch_signals(conn, %{alert: nil})
    assign(conn, :error, %{error: nil})
    ```
    """

    assert [
             "drifted.md:1: Dstar.patch_fragments/2 does not exist",
             "drifted.md:1: Dstar.start/2 does not exist",
             "drifted.md:1: Dstar.Nope does not exist",
             "drifted.md:2: Dstar.connect_stream does not exist",
             "drifted.md:10: Dstar.Page.mount does not exist",
             "drifted.md:6: Dstar.SSE.finish/1 does not exist"
           ] == reference_problems("drifted.md", doc)

    # `mount/2` is a `Dstar.Page` callback: fine to name, not callable.
    assert [
             "drifted.md:9: Dstar.patch_signals/1 does not exist",
             "drifted.md:10: Dstar.Page.mount/2 does not exist",
             "drifted.md:14: does not parse: " <> _
           ] = example_problems("drifted.md", doc)

    assert ["drifted.md:19: does not compile: undefined function missing/1" <> _] =
             compile_problems("drifted.md", doc)

    assert [
             "drifted.md:25: patches error to nil, which removes the signal" <> _,
             "drifted.md:26: patches name to nil, which removes the signal" <> _,
             "drifted.md:28: patches error to nil, which removes the signal" <> _,
             "drifted.md:31: patches alert to nil, which removes the signal" <> _,
             "drifted.md:33: patches alert to nil, which removes the signal" <> _
           ] = nil_patch_problems("drifted.md", doc)
  end

  describe "the Dispatch error plug in usage-rules/error-handling.md" do
    defmodule Handler do
      def handle_event(_conn, "crash", _signals), do: raise("boom")

      # Dstar.Stream.run/2 takes Plug's `{:plug_conn, :sent}` out of the
      # mailbox before `:info` runs.
      def handle_event(conn, "stream_then_crash", _signals) do
        {:ok, conn} = Dstar.Stream.open(conn)
        send(self(), :crash)
        Dstar.Stream.run(conn, info: fn :crash, _conn -> raise "boom" end)
      end
    end

    setup do
      name = "MyAppWeb.Plugs.DstarErrorHandler"
      file = "usage-rules/error-handling.md"

      {line, code} =
        Enum.find(elixir_blocks(File.read!(file)), fn {_line, code} ->
          code =~ "defmodule #{name} do"
        end)

      Code.with_diagnostics(fn -> compile(file, line, code) end)
      plug = Module.concat([name])
      on_exit(fn -> unload([plug]) end)

      %{plug: plug, opts: plug.init(modules: [Handler])}
    end

    test "answers a crash before SSE with an error signal", %{plug: plug, opts: opts} do
      conn = plug.call(event("crash"), opts)

      assert conn.status == 200
      assert %{"error" => "An unexpected error occurred" <> _} = Dstar.Test.patched_signals(conn)
    end

    test "re-raises once the handler has started the response", %{plug: plug, opts: opts} do
      assert_raise RuntimeError, "boom", fn -> plug.call(event("stream_then_crash"), opts) end
    end

    defp event(name) do
      route = %{"module" => Dstar.Actions.encode_module(Handler), "event" => name}
      %{Plug.Test.conn(:post, "/ds", "{}") | path_params: route}
    end
  end

  # ── Running a check over every shipped doc ──────────────────────────

  defp assert_no_problems(check) do
    problems = Enum.flat_map(shipped_docs(), &check.(&1, File.read!(&1)))
    assert problems == [], Enum.join(problems, "\n")
  end

  defp shipped_docs do
    for entry <- Mix.Project.config()[:package][:files],
        path <- markdown_under(entry),
        path not in @history,
        do: path
  end

  defp markdown_under(entry) do
    cond do
      File.dir?(entry) -> Path.wildcard(Path.join(entry, "**/*.md"))
      Path.extname(entry) == ".md" -> [entry]
      true -> []
    end
  end

  # ── Datastar client syntax ──────────────────────────────────────────

  defp client_syntax_problems(file, text) do
    {problems, _listing?} =
      text
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.flat_map_reduce(false, fn {line, no}, listing? ->
        listing? =
          if String.starts_with?(line, "#"), do: line == @ignored_forms_heading, else: listing?

        {if(listing?, do: [], else: not_datastar_1x(file, no, line)), listing?}
      end)

    problems
  end

  defp not_datastar_1x(file, no, line) do
    problems =
      for {form, fix} <- @not_datastar_1x, {start, length} <- matches(form, line) do
        {start, "#{file}:#{no}: #{binary_part(line, start, length)} is not Datastar 1.x: #{fix}"}
      end

    problems |> Enum.sort() |> Enum.map(&elem(&1, 1))
  end

  defp matches(form, line), do: form |> Regex.scan(line, return: :index) |> Enum.map(&hd/1)

  # ── Names in prose, HEEx and tables ─────────────────────────────────

  defp reference_problems(file, text) do
    lines = text |> String.split("\n") |> Enum.with_index(1)

    in_text =
      Enum.flat_map(lines, fn {line, no} ->
        (with_arity(line) ++ called(line) ++ modules(line))
        |> Enum.map(&"#{file}:#{no}: #{&1}")
      end)

    in_text ++ table_problems(file, lines)
  end

  defp with_arity(line) do
    for [_, module, fun, arities] <- Regex.scan(~r/#{@module}\.#{@fun}#{@arities}/, line),
        arity <- split_arities(arities),
        not exported?(to_module(module), fun, arity),
        do: "#{module}.#{fun}/#{arity} does not exist"
  end

  defp called(line) do
    for [_, module, fun] <- Regex.scan(~r/#{@module}\.#{@fun}\(/, line),
        not callable?(to_module(module), fun, :any),
        do: "#{module}.#{fun} does not exist"
  end

  defp modules(line) do
    for [_, module] <- Regex.scan(~r/#{@module}(?!\w|\.\*|[\w.]*\.[a-z_])/, line),
        module != "Dstar",
        not Code.ensure_loaded?(to_module(module)),
        do: "#{module} does not exist"
  end

  # The README lists arities in two tables: `| Function |` rows are functions
  # of `Dstar`, and `| Module |` rows name their module in the first cell.
  defp table_problems(file, lines) do
    {problems, _header} =
      Enum.flat_map_reduce(lines, nil, fn {line, no}, header ->
        cells = if String.starts_with?(line, "|"), do: cells(line), else: []
        header = if cells == [], do: nil, else: header || hd(cells)

        problems =
          for {module, cell} <- table_refs(header, cells),
              [_, fun, arities] <- Regex.scan(~r/`#{@fun}#{@arities}`/, cell),
              arity <- split_arities(arities),
              not exported?(to_module(module), fun, arity),
              do: "#{file}:#{no}: #{module}.#{fun}/#{arity} does not exist"

        {problems, header}
      end)

    problems
  end

  defp cells(row), do: row |> String.split("|", trim: true) |> Enum.map(&String.trim/1)

  defp table_refs("Function", [first | _]), do: [{"Dstar", first}]

  defp table_refs("Module", [first | rest]) do
    case Regex.run(~r/^`#{@module}`$/, first) do
      [_, module] -> Enum.map(rest, &{module, &1})
      nil -> []
    end
  end

  defp table_refs(_header, _cells), do: []

  # ── Elixir blocks ───────────────────────────────────────────────────

  defp example_problems(file, text) do
    Enum.flat_map(elixir_blocks(text), fn {line, code} ->
      case parse(file, line, code) do
        {:ok, ast} ->
          for {module, fun, arity, line} <- dstar_calls(ast),
              not callable?(Module.concat(module), Atom.to_string(fun), arity),
              do:
                "#{file}:#{line}: #{inspect(Module.concat(module))}.#{fun}/#{arity} does not exist"

        {:error, {meta, message, token}} ->
          ["#{file}:#{meta[:line]}: does not parse: #{parse_error(message)}#{token}"]
      end
    end)
  end

  defp compile_problems(file, text) do
    for {line, code} <- elixir_blocks(text),
        {:ok, ast} <- [parse(file, line, code)],
        only_modules?(ast) and not uses_app_module?(ast),
        {error_line, message} <- compile_errors(file, line, code),
        do: "#{file}:#{error_line}: does not compile: #{message}"
  end

  # A `nil` in a signal patch removes the signal. Checked on 2026-12-16 in
  # Chromium with bundles/datastar.js from github.com/starfederation/datastar
  # at v1.0.0 and v1.0.5: an element bound to a removed signal keeps what it
  # showed and ignores later patches to it. In library/src/engine/signals.ts,
  # `mergePatch` deletes the signal and the `deleteProperty` trap does not
  # notify the effects that read it.
  #
  # Patching `nil` is also the only way to remove a signal, so an example
  # that means to remove one says so: a comment line matching
  # `@removal_marker` directly above the call exempts that one call.
  @removal_marker ~r/^\s*#.*\bremoves the signals?\b/i

  defp nil_patch_problems(file, text) do
    lines = String.split(text, "\n")

    for {line, code} <- elixir_blocks(text),
        {:ok, ast} <- [parse(file, line, code)],
        {line, key} <- nil_patches(ast, lines),
        do:
          "#{file}:#{line}: patches #{key} to nil, which removes the signal and leaves " <>
            "the elements bound to it as they were: patch an empty value such as \"\", " <>
            "or put the comment \"# removes the signal\" on the line above a call that means to"
  end

  # `{line_of_the_map, key}` for each `nil` in a map literal given to
  # `patch_signals`, `Dstar.Signals.patch` or `Dstar.Signals.format_patch`,
  # unless the call is marked as a removal.
  defp nil_patches(ast, lines) do
    {_ast, found} =
      Macro.prewalk(ast, [], fn node, found ->
        if signal_patch?(node) and not marked_removal?(node, lines),
          do: {node, found ++ nil_keys(elem(node, 2))},
          else: {node, found}
      end)

    found
  end

  defp marked_removal?({_call, meta, _args}, lines),
    do: Enum.at(lines, meta[:line] - 2) =~ @removal_marker

  defp signal_patch?({:patch_signals, _, args}), do: is_list(args)
  defp signal_patch?({{:., _, [_module, :patch_signals]}, _, _}), do: true

  defp signal_patch?({{:., _, [{:__aliases__, _, [:Dstar, :Signals]}, fun]}, _, _}),
    do: fun in [:patch, :format_patch]

  defp signal_patch?(_node), do: false

  defp nil_keys(args) when is_list(args), do: Enum.flat_map(args, &nil_keys/1)

  defp nil_keys({:%{}, meta, pairs}) do
    Enum.flat_map(pairs, fn
      {key, nil} -> [{meta[:line], if(is_atom(key), do: key, else: Macro.to_string(key))}]
      {_key, value} -> nil_keys(value)
      _update -> []
    end)
  end

  defp nil_keys(_arg), do: []

  # `{first_line_of_code, code}` for each ```elixir fence, indented or not.
  defp elixir_blocks(text) do
    {blocks, _open} =
      text
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.flat_map_reduce(nil, fn {line, no}, open ->
        case {open, Regex.run(~r/^(\s*)```(\w*)\s*$/, line)} do
          {nil, [_, indent, lang]} ->
            {[], {lang, no + 1, String.length(indent), []}}

          {nil, nil} ->
            {[], nil}

          {{"elixir", start, _indent, code}, [_, _, ""]} ->
            {[{start, join(code)}], nil}

          {_open, [_, _, ""]} ->
            {[], nil}

          {{lang, start, indent, code}, _} ->
            {[], {lang, start, indent, [dedent(line, indent) | code]}}
        end
      end)

    blocks
  end

  defp join(reversed_lines), do: reversed_lines |> Enum.reverse() |> Enum.join("\n")

  defp dedent(line, indent) do
    {margin, rest} = String.split_at(line, indent)
    if String.trim(margin) == "", do: rest, else: line
  end

  # A block may be a fragment of a keyword list, such as one line of config.
  defp parse(file, line, code) do
    opts = [file: file, line: line, emit_warnings: false]

    with {:error, error} <- Code.string_to_quoted(code, opts),
         {:error, _} <- Code.string_to_quoted("[" <> code <> "\n]", opts) do
      {:error, error}
    end
  end

  defp parse_error({before, later}), do: before <> later
  defp parse_error(message), do: message

  # Every `Dstar.fun(...)` and `Dstar.Mod.fun(...)` in the block, as
  # `{module_parts, fun, arity, line}`. A piped call counts its piped argument.
  # `Dstar.fun(...)` with a literal `...` is elided, so its arity is unknown.
  defp dstar_calls(ast) do
    {_ast, calls} =
      Macro.prewalk(ast, [], fn
        {:&, _,
         [{:/, _, [{{:., meta, [{:__aliases__, _, [:Dstar | _] = module}, fun]}, _, []}, n]}]},
        calls ->
          {nil, [{module, fun, n, meta[:line]} | calls]}

        {:|>, _, [left, {{:., meta, [{:__aliases__, _, [:Dstar | _] = module}, fun]}, _, args}]},
        calls ->
          {[left | args], [{module, fun, arity(args, 1), meta[:line]} | calls]}

        {{:., meta, [{:__aliases__, _, [:Dstar | _] = module}, fun]}, _, args}, calls ->
          {args, [{module, fun, arity(args, 0), meta[:line]} | calls]}

        node, calls ->
          {node, calls}
      end)

    Enum.reverse(calls)
  end

  defp arity(args, piped) do
    if Enum.any?(args, &match?({:..., _, _}, &1)), do: :any, else: length(args) + piped
  end

  defp only_modules?({:__block__, _, forms}),
    do: forms != [] and Enum.all?(forms, &only_modules?/1)

  defp only_modules?({:defmodule, _, _}), do: true
  defp only_modules?(_form), do: false

  defp uses_app_module?(ast) do
    {_ast, found?} =
      Macro.prewalk(ast, false, fn
        {:use, _, [{:__aliases__, _, module} | _]} = node, found? ->
          {node, found? or not Code.ensure_loaded?(Module.concat(module))}

        node, found? ->
          {node, found?}
      end)

    found?
  end

  defp compile_errors(file, line, code) do
    {result, diagnostics} = Code.with_diagnostics(fn -> compile(file, line, code) end)

    case result do
      {:ok, modules} ->
        unload(modules)
        []

      {:error, exception} ->
        errors = for %{severity: :error} = diagnostic <- diagnostics, do: error_line(diagnostic)
        if errors == [], do: [{line, Exception.message(exception)}], else: errors
    end
  end

  defp compile(file, line, code) do
    {:ok, code |> Code.string_to_quoted!(file: file, line: line) |> Code.compile_quoted(file)}
  rescue
    exception -> {:error, exception}
  end

  defp error_line(%{position: position, message: message}) do
    line = if is_tuple(position), do: elem(position, 0), else: position
    {line, message |> String.split("\n") |> hd()}
  end

  defp unload(modules) do
    for module <- modules, module = module_name(module) do
      :code.delete(module)
      :code.purge(module)
    end
  end

  defp module_name({module, _bytecode}), do: module
  defp module_name(module), do: module

  # ── Looking names up in the compiled library ────────────────────────

  defp to_module(name), do: Module.concat([name])

  defp split_arities(arities), do: arities |> String.split(",") |> Enum.map(&String.to_integer/1)

  # Prose and tables may name a behaviour callback, such as
  # `Dstar.Page.mount/2`. A call needs a function or a macro.
  defp exported?(module, fun, arity) do
    callable?(module, fun, arity) or
      (function_exported?(module, :behaviour_info, 1) and
         named?(module.behaviour_info(:callbacks), fun, arity))
  end

  defp callable?(module, fun, arity) do
    Code.ensure_loaded?(module) and
      named?(module.__info__(:functions) ++ module.__info__(:macros), fun, arity)
  end

  defp named?(exports, fun, arity) do
    Enum.any?(exports, fn {name, n} -> Atom.to_string(name) == fun and arity in [n, :any] end)
  end
end
