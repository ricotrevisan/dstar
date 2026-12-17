defmodule Dstar.Page.PlugTest do
  use ExUnit.Case, async: false
  import Plug.Test
  import Dstar.Test

  alias Dstar.Page.Plug, as: PagePlug
  import ExUnit.CaptureLog

  defmodule CounterPage do
    use Dstar.Page

    def mount(conn, params) do
      assign(conn, count: String.to_integer(params["start"] || "0"))
    end

    def render(assigns) do
      ~H"""
      <div data-signals:count={@count}>
        <button data-on:click={event("increment")}>+1</button>
      </div>
      """
    end

    def handle_event(%{state: :chunked} = conn, "increment", signals) do
      count = (signals["count"] || 0) + 1

      conn
      |> patch_signals(%{count: count})
      |> patch(&history/1, value: count)
    end

    # A matched clause whose body fails: the top stack frame carries the
    # signals as call arguments, which the crash report must scrub.
    def handle_event(conn, "explode", signals) do
      explode(signals)
      conn
    end

    defp explode(%{"never" => :matches}), do: :ok

    defp history(assigns) do
      ~H"""
      <span id="history">Last: {@value}</span>
      """
    end
  end

  # render/1 uses the assign family on its own assigns, as a function
  # component may. The same render/1 must work on the GET and in patch/4.
  defmodule AssigningPage do
    use Dstar.Page

    def mount(conn, _params), do: assign(conn, count: 1, name: "rico")

    def render(assigns) do
      assigns =
        assigns
        |> assign(:label, "hello #{assigns.name}")
        |> assign_new(:fallback, fn -> "from assign_new" end)
        |> assign_new(:name, fn -> flunk("assign_new must keep an existing assign") end)
        |> update(:count, &(&1 + 1))

      ~H"""
      <div id="assigning">{@label} {@fallback} count={@count}</div>
      """
    end
  end

  defmodule Layouts do
    use Phoenix.Component

    def root(assigns) do
      ~H"""
      <html><title>{@page_title}</title><body data-path={@conn.request_path} data-name={@conn.assigns.name}>{@inner_content}</body></html>
      """
    end
  end

  defmodule CaptureChunkAdapter do
    def send_chunked(state, _status, _headers), do: {:ok, nil, state}

    def chunk(parent, data) do
      send(parent, {:chunk, IO.iodata_to_binary(data)})
      {:ok, parent}
    end
  end

  defmodule RedirectPage do
    use Dstar.Page

    def mount(conn, _params) do
      conn
      |> Plug.Conn.put_resp_header("location", "/login")
      |> Plug.Conn.send_resp(302, "")
    end

    def render(assigns), do: ~H'<div id="never">never rendered</div>'
  end

  defmodule BarePage do
    use Dstar.Page

    def render(assigns), do: ~H'<div id="bare">bare</div>'
  end

  defmodule HaltedPage do
    use Dstar.Page

    def mount(conn, _params) do
      conn
      |> Plug.Conn.send_resp(401, "unauthorized")
      |> Plug.Conn.halt()
    end

    def render(assigns), do: ~H'<div id="never-halted">never rendered</div>'
  end

  defmodule StreamPage do
    use Dstar.Page, idle_check: 50

    def render(assigns), do: ~H'<div id="s">stream</div>'

    def handle_connect(conn, _params) do
      send(conn.assigns.test_pid, {:connected, self()})
      conn
    end

    def handle_info({:tick, n}, conn), do: patch_signals(conn, %{tick: n})

    def handle_info({:ping, from}, conn) do
      send(from, :pong)
      conn
    end

    def handle_info(:halt_now, conn), do: {:halt, conn}
  end

  defmodule KeyedStreamPage do
    use Dstar.Page, idle_check: 50

    def render(assigns), do: ~H'<div id="k">keyed</div>'

    def stream_key(_conn), do: :test_scope

    def handle_connect(conn, _params) do
      send(conn.assigns.test_pid, {:keyed_connected, self()})
      conn
    end

    def handle_info(:halt_now, conn), do: {:halt, conn}
  end

  defmodule AuthEventPage do
    use Dstar.Page

    def render(assigns), do: ~H'<div id="a">auth event</div>'

    def authorize(conn, {:event, "secret"}) do
      conn
      |> Plug.Conn.send_resp(403, "Forbidden")
      |> Plug.Conn.halt()
    end

    def authorize(conn, {:event, "silent"}) do
      conn
      |> Plug.Conn.put_resp_header("x-denied", "1")
      |> Plug.Conn.send_resp(401, "Unauthorized")
    end

    def authorize(conn, {:event, _event}) do
      assign(conn, :from_authorize, true)
    end

    def handle_event(_conn, event, _signals) when event in ["secret", "silent"] do
      raise "unexpected handler for denied event #{event}"
    end

    def handle_event(conn, "increment", _signals) do
      patch_signals(conn, %{ok: true, from_authorize: conn.assigns.from_authorize})
    end
  end

  defmodule SmallPayloadPage do
    use Dstar.Page, max_signal_bytes: 8

    def render(assigns), do: ~H'<div id="small">small</div>'

    def handle_event(_, _, _), do: raise("unexpected event callback")
    def handle_connect(_, _), do: raise("unexpected connect callback")
  end

  defmodule AuthStreamPage do
    use Dstar.Page, idle_check: 50

    def render(assigns), do: ~H'<div id="as">auth stream</div>'

    def authorize(conn, {:stream, _params}) do
      case conn.assigns[:current_user] do
        nil ->
          conn
          |> Plug.Conn.send_resp(401, "Unauthorized")
          |> Plug.Conn.halt()

        user ->
          assign(conn, :scope_user, user)
      end
    end

    def stream_key(conn) do
      send(conn.assigns.test_pid, {:stream_key, conn.assigns.scope_user})
      {:auth_scope, conn.assigns.scope_user}
    end

    def handle_connect(conn, _params) do
      send(conn.assigns.test_pid, {:connected, self(), conn.assigns.scope_user})
      conn
    end

    def handle_info(:halt_now, conn), do: {:halt, conn}
  end

  describe "safe signal fetching (#29)" do
    test "malformed and non-object event payloads return 400 before SSE" do
      for body <- ["{", "[]", "null"] do
        conn =
          conn(:post, "/small/_event/test", body)
          |> Map.put(:path_params, %{"event" => "test"})
          |> PagePlug.call(PagePlug.init({:event, SmallPayloadPage}))

        assert conn.status == 400
        assert conn.state == :sent
        assert conn.resp_body == "Invalid signal payload"
      end
    end

    test "oversized event payloads return 413 before SSE" do
      conn =
        conn(:post, "/small/_event/test", ~s({"long":true}))
        |> Map.put(:path_params, %{"event" => "test"})
        |> PagePlug.call(PagePlug.init({:event, SmallPayloadPage}))

      assert conn.status == 413
      assert conn.state == :sent
      assert conn.resp_body == "Signal payload too large"
    end

    test "invalid stream payloads return before handle_connect" do
      conn =
        conn(:post, "/small", "[]")
        |> PagePlug.call(PagePlug.init({:stream, SmallPayloadPage}))

      assert conn.status == 400
      assert conn.state == :sent
    end
  end

  describe "authorize/2 before SSE (#28)" do
    alias Dstar.Utility.StreamRegistry

    test "denied events skip SSE and handle_event, with or without halt" do
      for {event, status, body, halted} <- [
            {"secret", 403, "Forbidden", true},
            {"silent", 401, "Unauthorized", false}
          ] do
        conn = PagePlug.call(event_conn(event, %{}), PagePlug.init({:event, AuthEventPage}))
        assert %{status: ^status, state: :sent, resp_body: ^body, halted: ^halted} = conn
      end
    end

    test "authorized event POSTs keep authorize/2 assigns and start SSE" do
      # Direct POST — no preceding GET / mount/2.
      conn = event_conn("increment", %{})
      conn = PagePlug.call(conn, PagePlug.init({:event, AuthEventPage}))

      assert conn.state == :chunked
      assert conn.status == 200
      assert_patched_signals(conn, %{ok: true, from_authorize: true})
    end

    test "rejects a stream POST with 401 before stream_key, register, or handle_connect" do
      conn = stream_conn("tab-denied") |> PagePlug.call(PagePlug.init({:stream, AuthStreamPage}))

      assert conn.status == 401
      assert conn.state == :sent
      assert conn.resp_body == "Unauthorized"
      refute_received {:stream_key, _}
      refute_received {:connected, _, _}
      assert StreamRegistry.owner({{:auth_scope, :alice}, "tab-denied"}) == :error
    end

    test "authorized stream POSTs keep authorize/2 assigns for stream_key and handle_connect" do
      conn = stream_conn("tab-ok") |> Plug.Conn.assign(:current_user, :alice)
      task = Task.async(fn -> PagePlug.call(conn, PagePlug.init({:stream, AuthStreamPage})) end)

      assert_receive {:stream_key, :alice}, 1_000
      assert_receive {:connected, stream_pid, :alice}, 1_000

      assert {:ok, ^stream_pid, _claim} =
               StreamRegistry.owner({{:auth_scope, :alice}, "tab-ok"})

      send(stream_pid, :halt_now)
      conn = Task.await(task, 2_000)
      assert conn.state == :chunked
    end
  end

  describe "event action (POST _event/:event)" do
    defp event_conn(event, signals) do
      conn(:post, "/counter/_event/#{event}")
      |> Map.put(:path_params, %{"event" => event})
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Map.put(:body_params, signals)
    end

    test "starts SSE and dispatches to handle_event with signals" do
      conn = event_conn("increment", %{"count" => 2})
      conn = PagePlug.call(conn, PagePlug.init({:event, CounterPage}))

      assert conn.state == :chunked
      assert conn.status == 200
      assert_patched_signals(conn, %{count: 3})
      assert_patched_element(conn, "#history")
    end

    test "reads a raw object and passes the adapter-updated conn to the handler" do
      conn =
        conn(:post, "/counter/_event/increment", ~s({"count":2}))
        |> Map.put(:path_params, %{"event" => "increment"})
        |> PagePlug.call(PagePlug.init({:event, CounterPage}))

      assert conn.state == :chunked
      assert conn.body_params == %{"count" => 2}
      assert_patched_signals(conn, %{count: 3})
    end

    test "an empty object reaches the handler on an open SSE connection" do
      conn = PagePlug.call(event_conn("increment", %{}), PagePlug.init({:event, CounterPage}))
      assert_patched_signals(conn, %{count: 1})
    end

    test "a FunctionClauseError inside a matched clause is logged without signals and re-raised" do
      log =
        capture_log(fn ->
          assert_raise FunctionClauseError, fn ->
            PagePlug.call(
              event_conn("explode", %{"password" => "hunter2"}),
              PagePlug.init({:event, CounterPage})
            )
          end
        end)

      assert log =~ "Dstar.Page.Plug: Dstar.Page.PlugTest.CounterPage.handle_event raised"
      assert log =~ "CounterPage.explode/1"
      assert log =~ "CounterPage.handle_event/3"
      refute log =~ "hunter2"
    end

    test "404s before SSE when the page has no handle_event/3" do
      conn = PagePlug.call(event_conn("anything", %{}), PagePlug.init({:event, BarePage}))

      assert conn.status == 404
      assert conn.state == :sent
      assert conn.resp_body == "Not found"
      assert ["text/plain" <> _] = Plug.Conn.get_resp_header(conn, "content-type")
    end

    test "an event no handle_event/3 clause matches ends the open SSE response cleanly" do
      put_debug_errors(:force)
      # The name comes from the URL, so the client chooses its length.
      event = "missing-" <> String.duplicate("x", 5_000)

      conn =
        event_conn(event, %{"password" => "hunter2"})
        |> Map.put(:adapter, {CaptureChunkAdapter, self()})

      {conn, log} =
        with_log(fn -> PagePlug.call(conn, PagePlug.init({:event, CounterPage})) end)

      assert conn.state == :chunked
      assert conn.status == 200
      refute_received {:chunk, _}

      assert [_one_warning] = Regex.scan(~r/\[warning\]/, log)
      assert log =~ "no Dstar.Page.PlugTest.CounterPage.handle_event/3 clause matched event"
      assert log =~ ~s("missing-xxx)
      assert byte_size(log) < 500
      refute log =~ "[error]"
      refute log =~ "hunter2"
    end

    test "debug_errors: true relays handler failures in the dev Mix environment without exposing signals in logs or console" do
      defmodule MatchErrorPage do
        use Dstar.Page

        def render(assigns), do: ~H'<div id="m">m</div>'

        def handle_event(_conn, "fail", signals) do
          %{"expected" => _} = signals
        end
      end

      put_debug_errors(true)

      for {page, event, error} <- [
            {CounterPage, "explode", FunctionClauseError},
            {MatchErrorPage, "fail", MatchError}
          ] do
        conn =
          event_conn(event, %{"password" => "hunter2", "csrf" => "SECRET-CSRF"})
          |> Map.put(:adapter, {CaptureChunkAdapter, self()})

        log =
          capture_log(fn ->
            exception =
              with_mix_env(:dev, fn ->
                assert_raise error, fn ->
                  PagePlug.call(conn, PagePlug.init({:event, page}))
                end
              end)

            refute inspect(exception) =~ "hunter2"
            refute inspect(exception) =~ "SECRET-CSRF"
          end)

        assert_receive {:chunk, relayed}
        assert relayed =~ "console.error"

        for output <- [log, relayed] do
          assert output =~ inspect(error)
          refute output =~ "hunter2"
          refute output =~ "SECRET-CSRF"
        end
      end
    end

    test "debug_errors: true sends nothing to the client outside the dev Mix environment" do
      put_debug_errors(true)

      for env <- [:prod, :test] do
        log = crash_log(env)

        refute_received {:chunk, _}
        assert log =~ "Dstar.Page.Plug: Dstar.Page.PlugTest.CounterPage.handle_event raised"
        assert log =~ "CounterPage.handle_event/3"
        assert log =~ "debug_errors: :force"
      end
    end

    test "debug_errors: :force relays outside the dev Mix environment" do
      put_debug_errors(:force)

      assert crash_log(:prod) =~ "CounterPage.handle_event/3"

      assert_received {:chunk, relayed}
      assert relayed =~ "console.error"
      assert relayed =~ "FunctionClauseError"
    end

    test "nothing is relayed by default, even in the dev Mix environment" do
      assert crash_log(:dev) =~ "CounterPage.handle_event/3"
      refute_received {:chunk, _}
    end

    # Crashes CounterPage under the given Mix environment on a conn whose
    # adapter forwards every chunk sent to the client as `{:chunk, binary}`.
    defp crash_log(mix_env) do
      conn = event_conn("explode", %{}) |> Map.put(:adapter, {CaptureChunkAdapter, self()})

      capture_log(fn ->
        with_mix_env(mix_env, fn ->
          assert_raise FunctionClauseError, fn ->
            PagePlug.call(conn, PagePlug.init({:event, CounterPage}))
          end
        end)
      end)
    end

    defp put_debug_errors(value) do
      previous = Application.fetch_env(:dstar, :debug_errors)
      Application.put_env(:dstar, :debug_errors, value)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:dstar, :debug_errors, value)
          :error -> Application.delete_env(:dstar, :debug_errors)
        end
      end)
    end

    # The relay asks Mix for the environment at run time, and the suite runs
    # in :test, so each case names the environment it is about.
    defp with_mix_env(env, fun) do
      previous = Mix.env()
      Mix.env(env)

      try do
        fun.()
      after
        Mix.env(previous)
      end
    end
  end

  defp stream_conn(tab_id) do
    conn(:post, "/keyed")
    |> Plug.Conn.assign(:test_pid, self())
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> Map.put(:body_params, %{"tabId" => tab_id})
  end

  defp start_stream(page, path) do
    conn = conn(:post, path) |> Plug.Conn.assign(:test_pid, self())
    Task.async(fn -> PagePlug.call(conn, PagePlug.init({:stream, page})) end)
  end

  describe "stream action (POST)" do
    test "404s when the page has no handle_connect" do
      conn = PagePlug.call(conn(:post, "/bare"), PagePlug.init({:stream, BarePage}))
      assert conn.status == 404
    end

    test "connects, dispatches handle_info, tolerates strays, halts on demand" do
      task = start_stream(StreamPage, "/stream")

      assert_receive {:connected, stream_pid}, 1_000

      send(stream_pid, {:tick, 7})
      send(stream_pid, :unmatched_stray_message)
      send(stream_pid, {:tick, 8})
      send(stream_pid, :halt_now)

      conn = Task.await(task, 2_000)

      assert conn.state == :chunked
      assert_patched_signals(conn, %{tick: 8})
      # The stray message did not kill the loop: tick 8 arrived after it.
    end

    test "leaves Bandit flow-control messages in the mailbox" do
      task = start_stream(StreamPage, "/stream")

      assert_receive {:connected, stream_pid}, 1_000

      # Bandit's HTTP/2 stream consumes these by selective receive in its
      # send path; the loop must skip them, not dispatch or drop them.
      send(stream_pid, {:bandit, {:send_window_update, 1234}})
      send(stream_pid, {:ping, self()})

      # The pong proves the loop processed a message queued BEHIND the
      # Bandit message, which therefore was skipped over, not consumed.
      assert_receive :pong, 1_000

      assert {:messages, [{:bandit, {:send_window_update, 1234}}]} =
               Process.info(stream_pid, :messages)

      send(stream_pid, :halt_now)
      conn = Task.await(task, 2_000)
      assert conn.state == :chunked
    end

    test "a keyed claim failure returns 503 before handle_connect or the loop" do
      registry = Process.whereis(Dstar.Utility.StreamRegistry)
      :ok = GenServer.stop(registry)

      conn =
        try do
          stream_conn("registry-down")
          |> PagePlug.call(PagePlug.init({:stream, KeyedStreamPage}))
        after
          {:ok, _pid} = Dstar.Utility.StreamRegistry.start(grace_ms: 100)
        end

      assert conn.status == 503
      assert conn.state == :sent
      assert conn.halted

      refute Plug.Conn.get_resp_header(conn, "content-type") == [
               "text/event-stream; charset=utf-8"
             ]

      refute_received {:keyed_connected, _pid}
    end

    test "opens via start_stream when stream_key/1 is defined" do
      task = start_stream(KeyedStreamPage, "/keyed")

      assert_receive {:keyed_connected, stream_pid}, 1_000
      send(stream_pid, :halt_now)

      conn = Task.await(task, 2_000)
      assert conn.state == :chunked
    end
  end

  describe "stream teardown (#18)" do
    alias Dstar.Utility.StreamRegistry

    defmodule TeardownPage do
      use Dstar.Page, idle_check: 50

      def render(assigns), do: ~H'<div id="t">teardown</div>'

      def stream_key(_conn), do: :teardown_scope

      def handle_connect(conn, _params) do
        send(conn.assigns.test_pid, {:connected, self()})
        conn
      end

      def handle_info({:ping, from}, conn) do
        send(from, :pong)
        conn
      end

      def handle_info(:halt_now, conn), do: {:halt, conn}
    end

    defmodule DisconnectPage do
      use Dstar.Page, idle_check: 50

      def render(assigns), do: ~H'<div id="d">disconnect</div>'

      def stream_key(_conn), do: :teardown_scope

      def handle_connect(conn, _params) do
        send(conn.assigns.test_pid, {:connected, self()})
        conn
      end

      def handle_disconnect(conn) do
        send(conn.assigns.test_pid, {:disconnected, self()})
        conn
      end

      def handle_info({:ping, from}, conn) do
        send(from, :pong)
        conn
      end

      def handle_info(:halt_now, conn), do: {:halt, conn}
    end

    # Keep workers alive past loop return, but always reap them after the test.
    defp worker(fun) do
      pid =
        spawn(fn ->
          fun.()
          Process.sleep(:infinity)
        end)

      on_exit(fn -> Process.exit(pid, :kill) end)
      pid
    end

    defp take_over(tab_id) do
      parent = self()

      pid =
        worker(fn ->
          :ok = StreamRegistry.replace_and_register({:teardown_scope, tab_id})
          send(parent, {:took_over, self()})
        end)

      assert_receive {:took_over, ^pid}, 1_000
      pid
    end

    # The stream must be driven by a process that OUTLIVES the loop, the way
    # a Bandit keep-alive connection process is reused for the next request.
    # Running it in a Task would let the process death clean the Registry up
    # and hide the leak entirely.
    defp run_stream(page, tab_id, opts \\ []) do
      parent = self()
      trap_exits? = Keyword.get(opts, :trap_exits, false)

      conn = stream_conn(tab_id) |> Plug.Conn.merge_assigns(Keyword.get(opts, :assigns, []))

      pid =
        worker(fn ->
          # Bandit connection processes trap exits; that is what turns the
          # registry's :replaced signal into a message instead of a kill.
          if trap_exits?, do: Process.flag(:trap_exit, true)

          # A callback's exception is caught here, as an adapter that keeps
          # its connection process would, so the process outlives the crash.
          try do
            returned = PagePlug.call(conn, PagePlug.init({:stream, page}))
            send(parent, {:loop_returned, returned})
          rescue
            exception -> send(parent, {:loop_raised, exception})
          end
        end)

      assert_receive {:connected, ^pid}, 1_000
      pid
    end

    test "releases its registry key when the loop halts" do
      pid = run_stream(TeardownPage, "tab-teardown-1")

      assert {:ok, ^pid, _claim} = StreamRegistry.owner({:teardown_scope, "tab-teardown-1"})

      send(pid, :halt_now)
      assert_receive {:loop_returned, _conn}, 1_000

      # The connection process is still alive — as it would be between
      # keep-alive requests — so nothing but the loop can have released this.
      assert Process.alive?(pid)
      assert StreamRegistry.owner({:teardown_scope, "tab-teardown-1"}) == :error
    end

    test "calls handle_disconnect/1 when the loop halts" do
      pid = run_stream(DisconnectPage, "tab-teardown-2")

      send(pid, :halt_now)

      assert_receive {:disconnected, ^pid}, 1_000
      assert_receive {:loop_returned, _conn}, 1_000
    end

    test "a takeover by a newer stream halts and tears down the old one (#17)" do
      # End to end: the old stream traps exits like a real connection
      # process, so the registry's :replaced signal lands as a message.
      # Without the library handling it, this stream would log an unhandled
      # message and keep running as a zombie holding the key.
      pid = run_stream(DisconnectPage, "tab-takeover", trap_exits: true)
      new_pid = take_over("tab-takeover")

      assert_receive {:disconnected, ^pid}, 2_000
      assert_receive {:loop_returned, _conn}, 1_000

      # Graceful: the old process released the key and was left alive,
      # rather than being killed mid-request.
      assert Process.alive?(pid)
      assert {:ok, ^new_pid, _claim} = StreamRegistry.owner({:teardown_scope, "tab-takeover"})
    end

    test "real Page streams support successive A to B to C takeovers" do
      key = {:teardown_scope, "tab-successive"}
      first = run_stream(DisconnectPage, "tab-successive", trap_exits: true)
      assert {:ok, ^first, _claim} = StreamRegistry.owner(key)

      second = run_stream(DisconnectPage, "tab-successive", trap_exits: true)
      assert_receive {:disconnected, ^first}, 1_000
      assert_receive {:loop_returned, _first_conn}, 1_000
      assert Process.alive?(first)
      assert {:ok, ^second, _claim} = StreamRegistry.owner(key)

      third = run_stream(DisconnectPage, "tab-successive", trap_exits: true)
      assert_receive {:disconnected, ^second}, 1_000
      assert_receive {:loop_returned, _second_conn}, 1_000
      assert Process.alive?(second)
      assert {:ok, ^third, _claim} = StreamRegistry.owner(key)

      send(third, {:ping, self()})
      assert_receive :pong, 1_000
      send(third, :halt_now)
      assert_receive {:disconnected, ^third}, 1_000
      assert_receive {:loop_returned, _third_conn}, 1_000
      assert StreamRegistry.owner(key) == :error
    end

    defmodule OwnReplacedClausePage do
      use Dstar.Page, idle_check: 50

      def render(assigns), do: ~H'<div id="o">own clause</div>'

      def stream_key(_conn), do: :teardown_scope

      def handle_connect(conn, _params) do
        send(conn.assigns.test_pid, {:connected, self()})
        conn
      end

      # Apps wrote this clause before the library handled the signal — it
      # must keep running, or their cleanup silently stops happening.
      def handle_info({:EXIT, _pid, :replaced}, conn) do
        # Longer than the test registry's grace window. The library must
        # release its generation before offering this callback or escalation
        # kills this reusable process halfway through cleanup.
        Process.sleep(150)
        send(conn.assigns.test_pid, {:own_clause_ran, self()})
        {:halt, conn}
      end

      def handle_info(:halt_now, conn), do: {:halt, conn}
    end

    test "a page's own {:EXIT, _, :replaced} clause still runs on takeover" do
      pid = run_stream(OwnReplacedClausePage, "tab-own-clause", trap_exits: true)
      take_over("tab-own-clause")

      # The clause sleeps on a timer, which fires late on a busy machine.
      assert_receive {:own_clause_ran, ^pid}
      assert_receive {:loop_returned, _conn}, 1_000
      assert Process.alive?(pid)
    end

    test "a takeover on a page with no such clause logs no unhandled-message warning" do
      log =
        capture_log(fn ->
          pid = run_stream(DisconnectPage, "tab-quiet", trap_exits: true)
          take_over("tab-quiet")

          assert_receive {:disconnected, ^pid}, 1_000
          assert_receive {:loop_returned, _conn}, 1_000
        end)

      refute log =~ "unhandled message"
    end

    test "a server shutdown runs handle_disconnect/1 once and logs no warning" do
      test = self()
      conn = stream_conn("tab-shutdown")

      log =
        capture_log(fn ->
          # Thousand Island's connection supervisor starts a connection
          # process that traps exits, then stops it with :shutdown.
          supervisor =
            spawn(fn ->
              spawn_link(fn ->
                Process.flag(:trap_exit, true)
                returned = PagePlug.call(conn, PagePlug.init({:stream, DisconnectPage}))
                send(test, {:loop_returned, returned})
                Process.sleep(:infinity)
              end)

              Process.sleep(:infinity)
            end)

          assert_receive {:connected, pid}, 1_000
          on_exit(fn -> Process.exit(pid, :kill) end)

          Process.exit(supervisor, :shutdown)

          assert_receive {:disconnected, ^pid}, 1_000
          assert_receive {:loop_returned, _conn}, 1_000
          assert Process.alive?(pid)
          assert StreamRegistry.owner({:teardown_scope, "tab-shutdown"}) == :error
        end)

      refute_received {:disconnected, _}
      refute log =~ "unhandled message"
    end

    test "a stale :replaced left in the mailbox does not kill the next stream" do
      # Keep-alive connection processes are reused across requests, and their
      # mailbox survives with them. A takeover signal that arrived after the
      # previous loop stopped receiving is still sitting there — it must not
      # be mistaken for a takeover of the stream that comes next.
      parent = self()

      conn = stream_conn("tab-stale")

      pid =
        worker(fn ->
          Process.flag(:trap_exit, true)
          # Left over from previous requests on this socket: one legacy
          # signal and one generation-tagged signal for a different claim.
          send(self(), {:EXIT, parent, :replaced})
          send(self(), {:EXIT, parent, {:replaced, make_ref()}})

          returned = PagePlug.call(conn, PagePlug.init({:stream, TeardownPage}))
          send(parent, {:loop_returned, returned})
        end)

      assert_receive {:connected, ^pid}, 1_000

      # A live stream answers; a poisoned one has already torn down.
      send(pid, {:ping, self()})
      assert_receive :pong, 1_000
      refute_received {:loop_returned, _}

      send(pid, :halt_now)
      assert_receive {:loop_returned, _conn}, 1_000
    end

    defmodule CrashPage do
      use Dstar.Page, idle_check: 50

      def render(assigns), do: ~H'<div id="c">crash</div>'

      def stream_key(_conn), do: :teardown_scope

      def handle_connect(conn, _params) do
        send(conn.assigns.test_pid, {:connected, self()})

        # Held until the test has seen the claim, so the release it asserts
        # afterwards cannot be one that never needed to happen.
        if conn.assigns[:crash_connect] do
          receive do: (:crash_now -> raise("connect boom"))
        end

        assign(conn, :subscribed, true)
      end

      def handle_info(:crash_now, _conn), do: raise("info boom")
      def handle_info(:halt_now, conn), do: {:halt, conn}

      def handle_disconnect(conn) do
        send(conn.assigns.test_pid, {:disconnected, self(), conn.assigns[:subscribed]})
        if conn.assigns[:crash_disconnect], do: raise("disconnect boom")
      end
    end

    # Crashes a live CrashPage stream and returns the log. The stream's
    # process survives: only the loop can have released the key.
    defp crash_stream(tab_id, assigns, message) do
      key = {:teardown_scope, tab_id}
      pid = run_stream(CrashPage, tab_id, assigns: assigns)
      assert {:ok, ^pid, _claim} = StreamRegistry.owner(key)

      log =
        capture_log(fn ->
          send(pid, :crash_now)
          assert_receive {:loop_raised, %RuntimeError{message: ^message}}, 1_000
        end)

      assert Process.alive?(pid)
      assert StreamRegistry.owner(key) == :error
      {pid, log}
    end

    test "a raise in handle_connect/2 releases the key and runs handle_disconnect/1 once" do
      {pid, log} = crash_stream("tab-crash-connect", [crash_connect: true], "connect boom")

      assert log =~ "CrashPage.handle_connect raised"
      # The conn handle_connect/2 was given: what it assigned was never returned.
      assert_received {:disconnected, ^pid, nil}
      refute_received {:disconnected, ^pid, _}
    end

    test "a raise in a matched handle_info/2 clause releases the key and runs handle_disconnect/1 once" do
      {pid, log} = crash_stream("tab-crash-info", [], "info boom")

      assert log =~ "CrashPage.handle_info raised"
      # The loop's conn at the time of the crash, with handle_connect/2's assigns.
      assert_received {:disconnected, ^pid, true}
      refute_received {:disconnected, ^pid, _}
    end

    test "a raise in handle_disconnect/1 after a callback crash does not hide that crash" do
      # crash_stream/3 asserts "info boom" is the exception that comes out.
      {pid, log} = crash_stream("tab-crash-both", [crash_disconnect: true], "info boom")

      assert_received {:disconnected, ^pid, true}
      assert log =~ "CrashPage.handle_disconnect raised"
    end

    test "a raise in handle_disconnect/1 is logged and cannot block registry cleanup" do
      key = {:teardown_scope, "tab-crash-disconnect"}
      pid = run_stream(CrashPage, "tab-crash-disconnect", assigns: [crash_disconnect: true])

      log =
        capture_log(fn ->
          send(pid, :halt_now)
          assert_receive {:loop_returned, _conn}, 1_000
        end)

      assert log =~ "CrashPage.handle_disconnect raised"
      assert Process.alive?(pid)
      assert StreamRegistry.owner(key) == :error
    end

    test "a page without handle_disconnect/1 still tears down" do
      assert Code.ensure_loaded?(TeardownPage)
      refute function_exported?(TeardownPage, :handle_disconnect, 1)

      pid = run_stream(TeardownPage, "tab-teardown-3")
      send(pid, :halt_now)

      assert_receive {:loop_returned, conn}, 1_000
      assert conn.state == :chunked
    end
  end

  describe "the client goes away mid-request" do
    # SSE starts, then every write fails with the given reason, as Bandit
    # reports a write to a connection the client closed.
    defmodule GoneAdapter do
      def send_chunked(reason, _status, _headers), do: {:ok, nil, reason}
      def chunk(reason, _data), do: {:error, reason}
    end

    defmodule LeavingPage do
      use Dstar.Page

      def render(assigns), do: ~H'<div id="leaving">leaving</div>'

      def stream_key(_conn), do: :leaving_scope

      def handle_event(conn, "save", _signals), do: write(conn)

      def handle_connect(conn, _params) do
        send(conn.assigns.test_pid, {:connected, self()})
        conn = assign(conn, :subscribed, true)
        if conn.assigns[:write_on_connect], do: write(conn), else: conn
      end

      def handle_info(:tick, conn), do: write(conn)

      def handle_disconnect(conn) do
        send(conn.assigns.test_pid, {:disconnected, self(), conn.assigns[:subscribed]})
      end

      # Code after a failed write must not run.
      defp write(conn) do
        conn = patch_signals(conn, %{saved: true})
        send(conn.assigns.test_pid, :ran_after_write)
        conn
      end
    end

    defp leaving_conn(path, reason, assigns \\ []) do
      conn(:post, path)
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Map.put(:body_params, %{"tabId" => "tab-leaving"})
      |> Plug.Conn.merge_assigns([test_pid: self()] ++ assigns)
      |> Map.put(:adapter, {GoneAdapter, reason})
    end

    defp leaving_event(reason) do
      "/leaving/_event/save"
      |> leaving_conn(reason)
      |> Map.put(:path_params, %{"event" => "save"})
      |> PagePlug.call(PagePlug.init({:event, LeavingPage}))
    end

    # Runs the stream in a process that outlives it, as an adapter's
    # connection process does, and returns what it ended with.
    defp leaving_stream(assigns, trigger) do
      conn = leaving_conn("/leaving", :closed, assigns)
      parent = self()

      pid =
        worker(fn ->
          result =
            try do
              {:returned, PagePlug.call(conn, PagePlug.init({:stream, LeavingPage}))}
            rescue
              exception -> {:raised, exception}
            end

          send(parent, {:stream_ended, self(), result})
        end)

      assert_receive {:connected, ^pid}
      trigger.(pid)
      assert_receive {:stream_ended, ^pid, result}
      {pid, result}
    end

    defp assert_quiet(log) do
      refute log =~ "[error]"
      refute log =~ "[warning]"
      refute log =~ "sse.ex"
    end

    test "an event whose write fails ends the request without logging a crash" do
      log = capture_log(fn -> send(self(), {:returned, leaving_event(:closed)}) end)

      assert_received {:returned, %Plug.Conn{state: :chunked}}
      refute_received :ran_after_write
      assert_quiet(log)
      assert log =~ "LeavingPage.handle_event"
    end

    test "an event whose write fails for another reason is logged and re-raised as before" do
      log =
        capture_log(fn ->
          assert_raise RuntimeError, "Failed to send SSE event: :etimedout", fn ->
            leaving_event(:etimedout)
          end
        end)

      assert log =~ "[error]"
      assert log =~ "LeavingPage.handle_event raised"
    end

    test "a stream whose handle_info/2 write fails ends, tears down once and logs no crash" do
      log =
        capture_log(fn ->
          {pid, result} = leaving_stream([], &send(&1, :tick))
          send(self(), {:result, pid, result})
        end)

      assert_received {:result, pid, {:returned, %Plug.Conn{state: :chunked}}}
      assert_received {:disconnected, ^pid, true}
      refute_received {:disconnected, ^pid, _}
      refute_received :ran_after_write
      assert Process.alive?(pid)
      assert Dstar.Utility.StreamRegistry.owner({:leaving_scope, "tab-leaving"}) == :error
      assert_quiet(log)
    end

    test "a stream whose handle_connect/2 write fails ends, tears down once and logs no crash" do
      log =
        capture_log(fn ->
          {pid, result} = leaving_stream([write_on_connect: true], fn _pid -> :ok end)
          send(self(), {:result, pid, result})
        end)

      assert_received {:result, pid, {:returned, %Plug.Conn{state: :chunked}}}
      # The conn handle_connect/2 was writing with, so its assigns are there.
      assert_received {:disconnected, ^pid, true}
      refute_received {:disconnected, ^pid, _}
      refute_received :ran_after_write
      assert Dstar.Utility.StreamRegistry.owner({:leaving_scope, "tab-leaving"}) == :error
      assert_quiet(log)
    end
  end

  describe "page action (GET)" do
    test "mounts and renders HTML 200" do
      conn = conn(:get, "/counter?start=5")
      conn = PagePlug.call(conn, PagePlug.init({:page, CounterPage}))

      assert conn.status == 200
      assert conn.state == :sent

      assert {"content-type", "text/html" <> _} =
               List.keyfind(conn.resp_headers, "content-type", 0)

      assert conn.resp_body =~ "data-signals:count=\"5\""
    end

    test "render/1 can call assign/3, assign_new/3 and update/3 on its assigns" do
      conn = PagePlug.call(conn(:get, "/assigning"), PagePlug.init({:page, AssigningPage}))

      assert conn.status == 200

      assert conn.resp_body ==
               ~s(<div id="assigning">hello rico from assign_new count=2</div>)
    end

    test "render/1 calling assign/3 renders the same through patch/4" do
      conn =
        conn(:post, "/assigning")
        |> Dstar.SSE.start()
        |> Dstar.Page.Helpers.patch(&AssigningPage.render/1, count: 1, name: "rico")

      assert conn.resp_body =~
               ~s(data: elements <div id="assigning">hello rico from assign_new count=2</div>)
    end

    test "the root layout and @conn still get the page's assigns" do
      conn =
        conn(:get, "/assigning")
        |> Plug.Conn.assign(:page_title, "Title")
        |> Phoenix.Controller.put_root_layout(html: {Layouts, :root})
        |> PagePlug.call(PagePlug.init({:page, AssigningPage}))

      assert conn.status == 200

      assert conn.resp_body ==
               ~s(<html><title>Title</title><body data-path="/assigning" data-name="rico">) <>
                 ~s(<div id="assigning">hello rico from assign_new count=2</div></body></html>)
    end

    test "works without a mount callback" do
      conn = PagePlug.call(conn(:get, "/bare"), PagePlug.init({:page, BarePage}))
      assert conn.status == 200
      assert conn.resp_body =~ "bare"
    end

    test "skips render when mount already sent a response" do
      conn = PagePlug.call(conn(:get, "/r"), PagePlug.init({:page, RedirectPage}))
      assert conn.status == 302
      refute conn.resp_body =~ "never rendered"
    end

    test "skips render when mount halts after sending (auth pattern)" do
      conn = PagePlug.call(conn(:get, "/h"), PagePlug.init({:page, HaltedPage}))
      assert conn.status == 401
      assert conn.halted
      refute conn.resp_body =~ "never rendered"
    end

    test "mounts pages the code server has not loaded yet" do
      # On a fresh VM (lazy code loading) the page beam sits on disk unloaded.
      # function_exported?/3 alone would report no mount/2 and skip it.
      [{mod, beam}] =
        Code.compile_string("""
        defmodule Dstar.Page.PlugTest.LazyPage do
          use Dstar.Page

          def mount(conn, _params), do: assign(conn, marker: "lazy-mounted")

          def render(assigns), do: ~H"<div id='lazy'>{@marker}</div>"
        end
        """)

      dir = Path.join(System.tmp_dir!(), "dstar_lazy_page_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "#{mod}.beam"), beam)
      true = Code.append_path(dir)

      on_exit(fn ->
        Code.delete_path(dir)
        :code.purge(mod)
        :code.delete(mod)
        File.rm_rf!(dir)
      end)

      # Unload the freshly created module so only the on-disk beam remains.
      :code.purge(mod)
      :code.delete(mod)
      :code.purge(mod)
      refute :erlang.module_loaded(mod)

      conn = PagePlug.call(conn(:get, "/lazy"), PagePlug.init({:page, mod}))

      assert conn.status == 200
      assert conn.resp_body =~ "lazy-mounted"
    end
  end
end
