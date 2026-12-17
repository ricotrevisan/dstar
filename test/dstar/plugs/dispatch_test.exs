defmodule Dstar.Plugs.DispatchTest do
  use ExUnit.Case, async: true
  import Plug.Test

  alias Dstar.Plugs.Dispatch
  alias Dstar.Actions
  import Dstar.Test
  import ExUnit.CaptureLog

  defmodule Counter do
    def handle_event(conn, event, signals) do
      conn |> Dstar.start() |> Dstar.patch_signals(%{event: event, signals: signals})
    end
  end

  defmodule Chat do
    def handle_event(conn, "send_message", %{"message" => message}) do
      conn |> Dstar.start() |> Dstar.patch_signals(%{message: message, sent: true})
    end
  end

  defp route(conn, module, event) do
    %{conn | path_params: %{"module" => Actions.encode_module(module), "event" => event}}
  end

  describe "init/1" do
    test "raises when :modules option is missing, naming it" do
      assert_raise ArgumentError,
                   ~r|Dstar.Plugs.Dispatch.init/1 requires the :modules option|,
                   fn ->
                     Dispatch.init(max_signal_bytes: 8)
                   end
    end

    test "indexes only the configured modules by encoded name" do
      for modules <- [[], [Counter], [Counter, Chat]] do
        opts = Dispatch.init(modules: modules)
        assert opts.lookup == Map.new(modules, &{Actions.encode_module(&1), &1})
      end
    end

    test "raises on invalid :max_signal_bytes" do
      for bad <- [nil, 0, -1, "100"] do
        assert_raise ArgumentError, ~r/:max_bytes must be a positive integer/, fn ->
          Dispatch.init(modules: [Counter], max_signal_bytes: bad)
        end
      end
    end
  end

  describe "call/2" do
    setup do
      opts = Dispatch.init(modules: [Counter, Chat])
      %{opts: opts}
    end

    test "passes the path event and parsed body to the chosen handler", %{opts: opts} do
      for {event, signals} <- [
            {"increment", %{"count" => 5}},
            {"decrement", %{"count" => 5}},
            {"reset", %{}}
          ] do
        conn = conn(:post, "/ds", signals) |> route(Counter, event) |> Dispatch.call(opts)
        assert %{state: :chunked, status: 200} = conn
        assert patched_signals(conn) == %{"event" => event, "signals" => signals}
      end
    end

    test "fetches query params and passes GET signals to the handler", %{opts: opts} do
      json = ~s({"count":10})
      query = URI.encode_query(%{"datastar" => json})
      conn = conn(:get, "/ds?" <> query) |> route(Counter, "increment") |> Dispatch.call(opts)
      assert conn.query_params == %{"datastar" => json}
      assert patched_signals(conn) == %{"event" => "increment", "signals" => %{"count" => 10}}
    end

    test "dispatches parsed and raw POST bodies to the second module", %{opts: opts} do
      signals = %{"message" => "Hello world"}

      for body <- [signals, Jason.encode!(signals)] do
        conn = conn(:post, "/ds", body) |> route(Chat, "send_message") |> Dispatch.call(opts)
        assert conn.body_params == signals
        assert patched_signals(conn) == %{"message" => "Hello world", "sent" => true}
      end
    end

    test "falls back to merged params when path params are empty", %{opts: opts} do
      params = %{"module" => Actions.encode_module(Counter), "event" => "increment"}
      conn = %{conn(:post, "/ds", %{"count" => 1}) | path_params: %{}, params: params}
      result = Dispatch.call(conn, opts)
      assert patched_signals(result) == %{"event" => "increment", "signals" => %{"count" => 1}}
    end

    test "rejects malformed and non-object signals before dispatch", %{opts: opts} do
      for body <- ["{", "[]", "null"] do
        conn = conn(:post, "/ds", body) |> route(Counter, "increment") |> Dispatch.call(opts)

        assert %{status: 400, state: :sent, halted: true, resp_body: "Invalid signal payload"} =
                 conn
      end
    end

    test "rejects signals over the configured byte limit" do
      opts = Dispatch.init(modules: [Counter], max_signal_bytes: 8)

      conn =
        conn(:post, "/ds", ~s({"count":100}))
        |> route(Counter, "increment")
        |> Dispatch.call(opts)

      assert %{status: 413, state: :sent, halted: true, resp_body: "Signal payload too large"} =
               conn
    end

    test "returns 404 for unknown and unregistered modules" do
      opts = Dispatch.init(modules: [Chat])

      for name <- ["unknown-module", Actions.encode_module(Counter)] do
        conn = %{conn(:post, "/ds") | path_params: %{"module" => name, "event" => "increment"}}
        assert %{status: 404, state: :sent, resp_body: "Not found"} = Dispatch.call(conn, opts)
      end
    end
  end

  describe "requests the handler has no code for" do
    defmodule NoHandler do
      def something_else, do: :ok
    end

    defp assert_plain_404(conn) do
      assert %{status: 404, state: :sent, resp_body: "Not found"} = conn
      assert ["text/plain" <> _] = Plug.Conn.get_resp_header(conn, "content-type")
    end

    test "an event no handle_event/3 clause matches gets a 404 and one warning" do
      opts = Dispatch.init(modules: [Chat])
      # The name comes from the URL, so the client chooses its length.
      event = "missing-" <> String.duplicate("x", 5_000)

      {conn, log} =
        with_log(fn ->
          conn(:post, "/ds", %{"password" => "hunter2"})
          |> route(Chat, event)
          |> Dispatch.call(opts)
        end)

      assert_plain_404(conn)

      assert [warning] = Dstar.TestLog.entries_about(log, inspect(Chat))
      assert warning =~ "[warning]"

      assert warning =~
               "Dstar.Plugs.Dispatch: no Dstar.Plugs.DispatchTest.Chat.handle_event/3 clause matched event"

      assert warning =~ ~s("missing-xxx)
      assert byte_size(warning) < 500
      refute log =~ "hunter2"
    end

    test "signals no clause head matches miss the same way as an unknown event" do
      opts = Dispatch.init(modules: [Chat])

      {conn, log} =
        with_log(fn ->
          conn(:post, "/ds", %{"text" => "no message key"})
          |> route(Chat, "send_message")
          |> Dispatch.call(opts)
        end)

      assert_plain_404(conn)

      assert [warning] = Dstar.TestLog.entries_about(log, inspect(Chat))
      assert warning =~ "[warning]"
      assert warning =~ ~s(Chat.handle_event/3 clause matched event "send_message")
    end

    test "a module without handle_event/3 gets a 404 before signals are read" do
      opts = Dispatch.init(modules: [NoHandler])

      # A malformed body would be a 400 if signals were read first.
      for body <- [%{}, "{"] do
        {conn, log} =
          with_log(fn ->
            conn(:post, "/ds", body) |> route(NoHandler, "anything") |> Dispatch.call(opts)
          end)

        assert_plain_404(conn)
        assert Dstar.TestLog.entries_about(log, inspect(NoHandler)) == []
      end
    end
  end

  describe "handler crashes" do
    defmodule RaisingHandler do
      def handle_event(_conn, "boom", _signals), do: raise("kaboom")
    end

    defmodule ClauseHandler do
      def handle_event(conn, "login", signals), do: login(conn, signals)

      defp login(conn, %{"remember" => true}), do: conn
    end

    defmodule MatchCrashHandler do
      def handle_event(_conn, "login", signals) do
        %{"missing" => _} = signals
      end
    end

    test "logs and reraises handler crashes" do
      opts = Dispatch.init(modules: [RaisingHandler])
      conn = conn(:post, "/ds", %{}) |> route(RaisingHandler, "boom")

      log =
        capture_log(fn ->
          assert_raise RuntimeError, "kaboom", fn ->
            Dispatch.call(conn, opts)
          end
        end)

      assert log =~ "Dstar.Plugs.Dispatch:"
      assert log =~ "RaisingHandler"
      assert log =~ "kaboom"
    end

    test "a FunctionClauseError inside a matched clause is re-raised, and neither the log nor the stacktrace carries request data" do
      opts = Dispatch.init(modules: [ClauseHandler])

      conn =
        conn(:post, "/ds", %{"password" => "hunter2", "csrf" => "CSRF-TOKEN"})
        |> route(ClauseHandler, "login")
        |> Plug.Conn.put_req_header("cookie", "_app_key=SESSION-COOKIE")
        |> Plug.Conn.put_req_header("authorization", "Bearer API-TOKEN")

      log =
        capture_log(fn ->
          {:error, %FunctionClauseError{}, stacktrace} =
            try do
              Dispatch.call(conn, opts)
            catch
              kind, exception -> {kind, exception, __STACKTRACE__}
            end

          refute Enum.any?(stacktrace, fn {_m, _f, args, _loc} -> is_list(args) end)
        end)

      assert log =~ "[error]"
      assert log =~ "FunctionClauseError"
      assert log =~ "ClauseHandler.login/2"

      for secret <- ["hunter2", "CSRF-TOKEN", "SESSION-COOKIE", "API-TOKEN"] do
        refute log =~ secret
      end
    end

    # SSE starts, then every write fails with the given reason, as Bandit
    # reports a write to a connection the client closed.
    defmodule GoneAdapter do
      def send_chunked(reason, _status, _headers), do: {:ok, nil, reason}
      def chunk(reason, _data), do: {:error, reason}
    end

    defmodule LeavingHandler do
      def handle_event(conn, "save", _signals) do
        conn = conn |> Dstar.start() |> Dstar.patch_signals(%{saved: true})
        send(self(), :ran_after_write)
        conn
      end
    end

    defp leave(reason) do
      opts = Dispatch.init(modules: [LeavingHandler])

      conn(:post, "/ds", %{})
      |> route(LeavingHandler, "save")
      |> Map.put(:adapter, {GoneAdapter, reason})
      |> Dispatch.call(opts)
    end

    test "a write that fails because the client has gone ends the request without logging a crash" do
      log = capture_log(fn -> send(self(), {:returned, leave(:closed)}) end)

      assert_received {:returned, %Plug.Conn{state: :chunked}}
      refute_received :ran_after_write

      entries = Dstar.TestLog.entries_about(log, "LeavingHandler")
      assert entries != []

      for entry <- entries do
        assert entry =~ "[debug]"
        refute entry =~ "sse.ex"
      end
    end

    test "a write that fails for another reason is logged and re-raised as before" do
      log =
        capture_log(fn ->
          assert_raise RuntimeError, "Failed to send SSE event: :etimedout", fn ->
            leave(:etimedout)
          end
        end)

      assert [entry] = Dstar.TestLog.entries_about(log, "LeavingHandler")
      assert entry =~ "[error]"
      assert entry =~ "Failed to send SSE event"
    end

    test "MatchError on signals or conn does not leak secrets into crash logs" do
      opts = Dispatch.init(modules: [MatchCrashHandler])

      conn =
        conn(:post, "/ds", %{"password" => "hunter2", "csrf" => "SECRET-CSRF"})
        |> route(MatchCrashHandler, "login")

      log =
        capture_log(fn ->
          exception =
            assert_raise MatchError, fn ->
              Dispatch.call(conn, opts)
            end

          refute inspect(exception.term) =~ "hunter2"
          refute inspect(exception.term) =~ "SECRET-CSRF"
        end)

      assert log =~ "MatchError"
      refute log =~ "hunter2"
      refute log =~ "SECRET-CSRF"
    end
  end
end
