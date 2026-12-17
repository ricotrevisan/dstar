defmodule Dstar.OptionsTest do
  use ExUnit.Case, async: true

  import Plug.Test

  alias Dstar.{Elements, Options, Scripts, Signals, SSE, Stream}
  alias Dstar.Page.Helpers
  alias Dstar.Plugs.{Dispatch, RenameCsrfParam}
  alias Dstar.Utility.StreamRegistry

  describe "reject_unknown!/3" do
    test "accepts no options, and any subset of the accepted keys" do
      assert Options.reject_unknown!([], "f/1", [:a, :b]) == :ok
      assert Options.reject_unknown!([b: 1], "f/1", [:a, :b]) == :ok
      assert Options.reject_unknown!([b: 1, a: 2, b: 3], "f/1", [:a, :b]) == :ok
    end

    test "names the function, each rejected key once, and the accepted keys" do
      assert_raise ArgumentError, "f/1 does not accept :c, :d. Accepted options: :a, :b.", fn ->
        Options.reject_unknown!([a: 1, c: 2, d: 3, c: 4], "f/1", [:a, :b])
      end
    end

    test "says so when the function takes no options at all" do
      assert_raise ArgumentError, "use M does not accept :a. It takes no options.", fn ->
        Options.reject_unknown!([a: 1], "use M", [])
      end
    end

    test "rejects anything that is not a keyword list" do
      for opts <- [[:a], [{"a", 1}], [{:a, 1} | :b], %{a: 1}, :a, nil] do
        assert_raise ArgumentError, ~r|^f/1 expects its options as a keyword list, got: |, fn ->
          Options.reject_unknown!(opts, "f/1", [:a])
        end
      end
    end
  end

  # Every public function that takes options, with a value for each option it
  # accepts, in the order its error message lists them. The action helpers
  # (`Dstar.post/2,3` and the other verbs) take their options in two shapes
  # and are covered in actions_test.exs.
  #
  # The functions of `Dstar` hand their options on, so their message names
  # the function that checked: the fourth element.
  @event [event_id: "e1", retry: 2000]
  @elements [selector: "#a", mode: :inner, namespace: :svg, use_view_transitions: true] ++ @event
  @insert [namespace: :svg, use_view_transitions: true] ++ @event
  @remove [namespace: :svg, use_view_transitions: true] ++ @event
  @signals [only_if_missing: true] ++ @event
  @script [auto_remove: false, attributes: %{type: "module"}] ++ @event
  @redirect [external: true, allow: ["ok.example"]] ++ @script
  @console_log [level: :warn] ++ @script
  @stream [max_bytes: 1000, claim_timeout: 1000]
  @html ~s(<p id="a">x</p>)

  defp functions do
    [
      {{Elements, :patch, 3}, @elements, &Elements.patch(new_conn(), @html, &1)},
      {{Elements, :format_patch, 2}, @elements, &Elements.format_patch(@html, &1)},
      {{Elements, :remove, 3}, @remove, &Elements.remove(new_conn(), "#a", &1)},
      {{Elements, :format_remove, 2}, @remove, &Elements.format_remove("#a", &1)},
      {{Elements, :append, 4}, @insert, &Elements.append(new_conn(), @html, "#list", &1)},
      {{Elements, :upsert, 3}, @insert, &Elements.upsert(new_conn(), @html, &1)},
      {{Signals, :fetch, 2}, [max_bytes: 1000], &Signals.fetch(new_conn(), &1)},
      {{Signals, :patch, 3}, @signals, &Signals.patch(new_conn(), %{a: 1}, &1)},
      {{Signals, :patch_raw, 3}, @signals, &Signals.patch_raw(new_conn(), ~s({"a":1}), &1)},
      {{Signals, :format_patch, 2}, @signals, &Signals.format_patch(%{a: 1}, &1)},
      {{Signals, :remove_signals, 3}, @signals, &Signals.remove_signals(new_conn(), "a", &1)},
      {{Signals, :nudge, 3}, @signals, &Signals.nudge(new_conn(), "posts", &1)},
      {{Signals, :format_remove, 2}, @signals, &Signals.format_remove("a", &1)},
      {{SSE, :send_event, 4}, @event, &SSE.send_event(open_conn(), "ping", "x", &1)},
      {{SSE, :send_event!, 4}, @event, &SSE.send_event!(open_conn(), "ping", "x", &1)},
      {{SSE, :format_event, 3}, @event, &SSE.format_event("ping", "x", &1)},
      {{Scripts, :execute, 3}, @script, &Scripts.execute(new_conn(), "go()", &1)},
      {{Scripts, :redirect, 3}, @redirect, &Scripts.redirect(new_conn(), "/next", &1)},
      {{Scripts, :console_log, 3}, @console_log, &Scripts.console_log(new_conn(), "hi", &1)},
      {{Stream, :open, 2}, [key: :options_test] ++ @stream, &Stream.open(new_conn(), &1)},
      {{Stream, :run, 2}, run_callbacks() ++ [idle_check: 1000], &run_until_stopped/1},
      {{StreamRegistry, :start_stream, 3}, @stream,
       &StreamRegistry.start_stream(new_conn(), :k, &1)},
      {{Dispatch, :init, 1}, [modules: [], max_signal_bytes: 1000], &Dispatch.init/1},
      {{RenameCsrfParam, :init, 1}, [from: "token", datastar_param: "ds", max_bytes: 1000],
       &RenameCsrfParam.init/1},
      {{Helpers, :event, 2}, [opts: "{}", verb: :post], &Helpers.event("save", &1)},
      {{Helpers, :connect, 1}, [opts: "{}", include_search: true], &Helpers.connect/1},
      {{Helpers, :patch, 4}, @elements, &Helpers.patch(new_conn(), fn _ -> @html end, [], &1)},
      {{Dstar, :start_stream, 3}, @stream, &Dstar.start_stream(new_conn(), :k, &1),
       "Dstar.Utility.StreamRegistry.start_stream/3"},
      {{Dstar, :fetch_signals, 2}, [max_bytes: 1000], &Dstar.fetch_signals(new_conn(), &1),
       "Dstar.Signals.fetch/2"},
      {{Dstar, :patch_signals, 3}, @signals, &Dstar.patch_signals(new_conn(), %{a: 1}, &1),
       "Dstar.Signals.patch/3"},
      {{Dstar, :remove_signals, 3}, @signals, &Dstar.remove_signals(new_conn(), "a", &1),
       "Dstar.Signals.remove_signals/3"},
      {{Dstar, :nudge, 3}, @signals, &Dstar.nudge(new_conn(), "posts", &1),
       "Dstar.Signals.nudge/3"},
      {{Dstar, :patch_elements, 3}, @elements, &Dstar.patch_elements(new_conn(), @html, &1),
       "Dstar.Elements.patch/3"},
      {{Dstar, :remove_elements, 3}, @remove, &Dstar.remove_elements(new_conn(), "#a", &1),
       "Dstar.Elements.remove/3"},
      {{Dstar, :append_elements, 4}, @insert,
       &Dstar.append_elements(new_conn(), @html, "#list", &1), "Dstar.Elements.append/4"},
      {{Dstar, :upsert_elements, 3}, @insert, &Dstar.upsert_elements(new_conn(), @html, &1),
       "Dstar.Elements.upsert/3"},
      {{Dstar, :execute_script, 3}, @script, &Dstar.execute_script(new_conn(), "go()", &1),
       "Dstar.Scripts.execute/3"},
      {{Dstar, :redirect, 3}, @redirect, &Dstar.redirect(new_conn(), "/next", &1),
       "Dstar.Scripts.redirect/3"},
      {{Dstar, :console_log, 3}, @console_log, &Dstar.console_log(new_conn(), "hi", &1),
       "Dstar.Scripts.console_log/3"}
    ]
    |> Enum.map(fn
      {mfa, opts, call} -> {mfa, opts, call, name(mfa)}
      entry -> entry
    end)
  end

  defp name({module, function, arity}), do: "#{inspect(module)}.#{function}/#{arity}"

  defp new_conn, do: conn(:post, "/", ~s({"a":1}))
  defp open_conn, do: SSE.start(new_conn())

  defp run_callbacks do
    [
      connect: & &1,
      info: fn _message, conn -> {:halt, conn} end,
      replaced: fn _message, conn -> conn end,
      disconnect: fn _conn -> :ok end
    ]
  end

  # run/2 loops until a callback halts, so queue the message that halts it.
  defp run_until_stopped(opts) do
    send(self(), :stop)
    Stream.run(open_conn(), opts)
  end

  test "every function rejects a key it does not document, naming itself and what it accepts" do
    for {_mfa, opts, call, reports_as} <- functions() do
      accepted = Enum.map_join(Keyword.keys(opts), ", ", &inspect/1)

      assert_raise ArgumentError,
                   "#{reports_as} does not accept :not_an_option. Accepted options: #{accepted}.",
                   fn -> call.(not_an_option: true) end
    end
  end

  test "every function rejects options that are not a keyword list" do
    for {_mfa, _opts, call, reports_as} <- functions() do
      assert_raise ArgumentError,
                   "#{reports_as} expects its options as a keyword list, got: [:oops]",
                   fn -> call.([:oops]) end
    end
  end

  test "every function still takes all the options it documents" do
    for {_mfa, opts, call, _reports_as} <- functions() do
      call.(opts)
    end
  end

  # The check, the @spec and the docs must name the same options. The check
  # is pinned by the messages above; these two pin the other sides to it.
  test "each @spec names exactly the options the function accepts" do
    for {mfa, opts, _call, _reports_as} <- functions() do
      assert Enum.sort(spec_option_keys(mfa)) == Enum.sort(Keyword.keys(opts)),
             "#{name(mfa)}: the @spec and the accepted options differ"
    end
  end

  test "each function's docs mention every option it accepts" do
    for {mfa, opts, _call, _reports_as} <- functions(), key <- Keyword.keys(opts) do
      assert docs(mfa) =~ "`#{inspect(key)}`",
             "#{name(mfa)}: the docs do not mention #{inspect(key)}"
    end
  end

  # The option keys of the last argument: `[{:a, type} | {:b, type}]`.
  defp spec_option_keys({module, function, arity}) do
    {:ok, specs} = Code.Typespec.fetch_specs(module)
    {_, [spec]} = List.keyfind(specs, {function, arity}, 0)
    {:type, _, :fun, [{:type, _, :product, arguments}, _return]} = spec
    {:type, _, :list, [element]} = List.last(arguments)

    members =
      case element do
        {:type, _, :union, members} -> members
        member -> [member]
      end

    for {:type, _, :tuple, [{:atom, _, key}, _type]} <- members, do: key
  end

  # A plug documents the options of init/1 in its @moduledoc.
  defp docs({module, function, arity}) do
    {:docs_v1, _, _, _, %{"en" => moduledoc}, _, docs} = Code.fetch_docs(module)

    Enum.find_value(docs, moduledoc, fn
      {{:function, ^function, ^arity}, _, _, %{"en" => doc}, _} -> doc
      _other -> nil
    end)
  end
end
