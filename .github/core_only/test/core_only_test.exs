defmodule CoreOnlyTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test
  import Dstar.Test

  defmodule Counter do
    def handle_event(conn, "increment", signals) do
      conn
      |> Dstar.SSE.start()
      |> Dstar.Signals.patch(%{count: signals["count"] + 1})
      |> Dstar.Elements.patch({:safe, [~s(<p id="total">), "one more", "</p>"]})
      |> Dstar.Scripts.console_log("incremented")
    end
  end

  defmodule Router do
    use Plug.Router

    plug Plug.Parsers, parsers: [:json], json_decoder: Jason
    plug Dstar.Plugs.RenameCsrfParam
    plug Plug.CSRFProtection
    plug :match
    plug :dispatch

    match "/ds/:module/:event", to: Dstar.Plugs.Dispatch, init_opts: [modules: [Counter]]
  end

  @base "/ds/#{Dstar.Actions.encode_module(Counter)}"
  @path @base <> "/increment"

  defp post_signals(path \\ @path, signals) do
    token = Plug.CSRFProtection.get_csrf_token()

    conn(:post, path, Jason.encode!(signals.(token)))
    |> put_req_header("content-type", "application/json")
    |> init_test_session(%{"_csrf_token" => Plug.CSRFProtection.dump_state()})
    |> Router.call(Router.init([]))
  end

  defp refute_dstar_process do
    assert :application_controller.get_master(:dstar) == :undefined
    assert Process.whereis(Dstar.Utility.StreamRegistry) == nil
  end

  test "Phoenix and LiveView are not installed" do
    deps = Map.keys(Mix.Project.deps_paths())

    assert :dstar in deps
    refute Enum.any?(deps, &String.starts_with?(Atom.to_string(&1), "phoenix"))

    for module <- [Phoenix, Phoenix.Component, Phoenix.LiveView, Phoenix.HTML.Safe] do
      refute Code.ensure_loaded?(module)
    end

    refute_dstar_process()
  end

  test "an action reaches its handler through both plugs and patches the page" do
    assert Dstar.Actions.post(Counter, "increment") == ~s|@post("#{@path}")|

    conn = post_signals(&%{csrf: &1, count: 1})

    assert conn.status == 200
    assert get_resp_header(conn, "content-type") == ["text/event-stream; charset=utf-8"]
    assert_patched_signals(conn, %{count: 2})

    assert [_signals, elements, script] = sse_events(conn)
    assert elements.type == "datastar-patch-elements"
    assert elements.data == [~s(elements <p id="total">one more</p>)]
    # Either quoting: the literal JavaScript is not part of the API.
    assert Enum.any?(script.data, &(&1 =~ ~r/console\.log\(['"]incremented['"]\)/))

    refute_dstar_process()
  end

  test "an event the handler has no clause for is answered with a 404" do
    {conn, log} =
      ExUnit.CaptureLog.with_log(fn -> post_signals(@base <> "/unknown", &%{csrf: &1}) end)

    assert %{status: 404, state: :sent, resp_body: "Not found"} = conn
    assert log =~ ~s(no CoreOnlyTest.Counter.handle_event/3 clause matched event "unknown")
  end

  test "a request without the csrf signal is rejected before the handler" do
    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      post_signals(fn _token -> %{count: 1} end)
    end
  end

  test "without Phoenix.HTML.Safe, elements must be a string or a safe tuple" do
    assert Dstar.Elements.format_patch("<i id=a></i>") =~ "data: elements <i id=a></i>\n"

    assert_raise ArgumentError, ~r/expected a binary string or \{:safe, iodata\} tuple/, fn ->
      Dstar.Elements.format_patch(~c"<i id=a></i>")
    end
  end

  test "a misspelt option raises in the core and in both plugs" do
    for {call, message} <- [
          {fn -> Dstar.Elements.format_patch("<i id=a></i>", selectr: "#a") end,
           "Dstar.Elements.format_patch/2 does not accept :selectr."},
          {fn -> Dstar.Signals.fetch(conn(:post, "/"), max_byte: 1) end,
           "Dstar.Signals.fetch/2 does not accept :max_byte."},
          {fn -> Dstar.Plugs.Dispatch.init(modules: [Counter], max_signal_byte: 1) end,
           "Dstar.Plugs.Dispatch.init/1 does not accept :max_signal_byte."},
          {fn -> Dstar.Plugs.RenameCsrfParam.init(form: "csrf") end,
           "Dstar.Plugs.RenameCsrfParam.init/1 does not accept :form."},
          {fn -> Dstar.post(Counter, "increment", prefx: "/admin") end,
           "Dstar.Actions.post/3 does not accept :prefx."}
        ] do
      error = assert_raise ArgumentError, call
      assert String.starts_with?(error.message, message)
    end
  end
end
