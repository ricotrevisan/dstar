defmodule Dstar.StreamTest do
  # The registry is a single named process shared by every test.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Plug.Test

  alias Dstar.Stream
  alias Dstar.Utility.StreamRegistry

  # A connection whose next write fails, like a socket the client closed.
  defmodule ClosedAdapter do
    def chunk(parent, data) do
      send(parent, {:probe, IO.iodata_to_binary(data)})
      {:error, :closed}
    end
  end

  defp keyed_conn(tab_id) do
    conn(:post, "/stream") |> Map.put(:body_params, %{"tabId" => tab_id})
  end

  # Stay alive after run/2 returns: process death would mask a missing release.
  defp start_holder({scope, tab_id}, opts) do
    parent = self()
    connect = Keyword.get(opts, :connect, &Function.identity/1)

    ready = fn conn ->
      conn = connect.(conn)
      send(parent, {:connected, self()})
      conn
    end

    pid =
      spawn(fn ->
        Process.flag(:trap_exit, true)
        {:ok, conn} = Stream.open(keyed_conn(tab_id), key: scope)
        final = Stream.run(conn, Keyword.put(opts, :connect, ready))
        send(parent, {:stream_done, self(), final})
        Process.sleep(:infinity)
      end)

    on_exit(fn -> Process.exit(pid, :kill) end)
    assert_receive {:connected, ^pid}, 1_000
    pid
  end

  describe "open/2" do
    test "without :key starts an unkeyed SSE stream" do
      assert {:ok, conn} = Stream.open(conn(:post, "/stream"))
      assert conn.state == :chunked
    end

    test "with :key claims {key, tabId} before SSE starts" do
      key = make_ref()
      assert {:ok, conn} = Stream.open(keyed_conn("tab-open"), key: key)

      assert conn.state == :chunked
      assert {:ok, pid, _claim} = StreamRegistry.owner({key, "tab-open"})
      assert pid == self()

      StreamRegistry.release(conn)
    end

    test "with :key but no usable tabId falls back to an unkeyed stream" do
      assert {:ok, conn} = Stream.open(conn(:post, "/stream"), key: make_ref())
      assert conn.state == :chunked
    end

    test "a refused claim is an {:error, conn} 503, never SSE" do
      :ok = GenServer.stop(StreamRegistry)

      result =
        try do
          Stream.open(keyed_conn("tab-down"), key: make_ref())
        after
          {:ok, _pid} = StreamRegistry.start(grace_ms: 100)
        end

      assert {:error, conn} = result
      assert conn.status == 503
      assert conn.halted
    end

    test "passes :max_bytes to the signal read" do
      body = Jason.encode!(%{tabId: "tab-big", pad: String.duplicate("x", 200)})

      conn =
        conn(:post, "/stream", body)
        |> Plug.Conn.put_req_header("content-type", "application/json")

      assert {:error, conn} = Stream.open(conn, key: make_ref(), max_bytes: 50)
      assert conn.status == 413
    end

    test "passes :claim_timeout to the claim" do
      registry = Process.whereis(StreamRegistry)
      :ok = :sys.suspend(registry)

      {result, _log} =
        with_log(fn ->
          try do
            Stream.open(keyed_conn("tab-stalled"), key: make_ref(), claim_timeout: 50)
          after
            :ok = :sys.resume(registry)
          end
        end)

      assert {:error, conn} = result
      assert conn.status == 503

      # The default would also end in a 503, after 5 seconds. A value the
      # registry rejects shows the option reaches it.
      assert_raise ArgumentError, fn ->
        Stream.open(keyed_conn("tab-stalled"), key: make_ref(), claim_timeout: 0)
      end
    end
  end

  describe "run/2" do
    test "dispatches messages to :info until it halts, then :disconnect" do
      {:ok, conn} = Stream.open(conn(:post, "/stream"))
      send(self(), {:tick, 1})
      send(self(), :stop)

      final =
        Stream.run(conn,
          info: fn
            {:tick, n}, conn -> Dstar.Signals.patch(conn, %{tick: n})
            :stop, conn -> {:halt, conn}
          end,
          disconnect: fn conn -> send(self(), {:disconnected, conn}) end
        )

      assert_received {:disconnected, ^final}
      assert Dstar.Test.patched_signals(final) == %{"tick" => 1}
    end

    test "skips {:plug_conn, :sent} and leaves Bandit and Thousand Island messages in the mailbox" do
      {:ok, conn} = Stream.open(conn(:post, "/stream"))
      flow_control = {:bandit, {:send_window_update, 1}}
      send(self(), {:plug_conn, :sent})
      send(self(), flow_control)
      send(self(), :read_timeout)
      send(self(), :stop)

      # Any internal message dispatched to :info would fail the match.
      Stream.run(conn, info: fn :stop, conn -> {:halt, conn} end)
      assert_received ^flow_control
      assert_received :read_timeout
      refute_received {:plug_conn, :sent}
      refute_received :stop
    end

    test "a takeover releases the claim, then runs :replaced and :disconnect" do
      scope = make_ref()
      key = {scope, "tab-takeover"}
      parent = self()

      old =
        start_holder(key,
          replaced: fn msg, conn ->
            send(parent, {:replaced, msg, StreamRegistry.owner(key)})
            # Hold the callback past the grace period to prove release happened first.
            receive do: (:continue -> conn)
          end,
          disconnect: fn _conn -> send(parent, :old_disconnected) end
        )

      ref = Process.monitor(old)
      assert {:ok, new} = Stream.open(keyed_conn("tab-takeover"), key: scope)
      assert_receive {:replaced, {:EXIT, _pid, :replaced}, {:ok, ^parent, _claim}}, 1_000
      refute_receive {:DOWN, ^ref, :process, ^old, _}, 150
      refute_received :old_disconnected
      send(old, :continue)
      assert_receive :old_disconnected
      assert_receive {:stream_done, ^old, _conn}
      assert Process.alive?(old)
      StreamRegistry.release(new)
    end

    test ":replaced may return {:halt, conn}, which means the same as the conn" do
      scope = make_ref()
      parent = self()

      old =
        start_holder({scope, "tab-halt"},
          replaced: fn _msg, conn -> {:halt, Plug.Conn.assign(conn, :replaced, true)} end,
          disconnect: fn conn -> send(parent, {:disconnected, conn.assigns}) end
        )

      assert {:ok, new} = Stream.open(keyed_conn("tab-halt"), key: scope)
      assert_receive {:disconnected, %{replaced: true}}, 1_000
      assert_receive {:stream_done, ^old, %Plug.Conn{assigns: %{replaced: true}}}, 1_000
      StreamRegistry.release(new)
    end

    test "ignores replacement signals from a stale generation" do
      key = {make_ref(), "tab-stale"}
      parent = self()

      pid =
        start_holder(key,
          info: fn
            :ping, conn ->
              send(parent, :pong)
              conn

            :stop, conn ->
              {:halt, conn}
          end
        )

      send(pid, {:EXIT, self(), {:replaced, make_ref()}})
      send(pid, {:EXIT, self(), :replaced})
      send(pid, :ping)

      assert_receive :pong
      assert {:ok, ^pid, _claim} = StreamRegistry.owner(key)

      send(pid, :stop)
      assert_receive {:stream_done, ^pid, _conn}
      assert StreamRegistry.owner(key) == :error
    end

    # Reports what :disconnect saw: the conn it was given and whether the
    # claim was already released.
    defp report_disconnect(key) do
      fn conn -> send(self(), {:disconnected, conn.assigns, StreamRegistry.owner(key)}) end
    end

    test "a raise in :connect releases the claim, runs :disconnect, then re-raises" do
      scope = make_ref()
      key = {scope, "tab-raise-connect"}
      {:ok, conn} = Stream.open(keyed_conn("tab-raise-connect"), key: scope)

      assert_raise RuntimeError, "boom", fn ->
        Stream.run(conn, connect: fn _ -> raise "boom" end, disconnect: report_disconnect(key))
      end

      assert_received {:disconnected, %{}, :error}
      refute_received {:disconnected, _, _}
      assert StreamRegistry.owner(key) == :error
    end

    test "a raise in :info releases the claim, runs :disconnect with the loop's conn, then re-raises" do
      scope = make_ref()
      key = {scope, "tab-raise-info"}
      {:ok, conn} = Stream.open(keyed_conn("tab-raise-info"), key: scope)
      send(self(), :go)

      assert_raise RuntimeError, "boom", fn ->
        Stream.run(conn,
          connect: &Plug.Conn.assign(&1, :topic, "room"),
          info: fn :go, _ -> raise "boom" end,
          disconnect: report_disconnect(key)
        )
      end

      assert_received {:disconnected, %{topic: "room"}, :error}
      refute_received {:disconnected, _, _}
      assert StreamRegistry.owner(key) == :error
    end

    test "a throw or exit in a callback tears down the same way" do
      {:ok, conn} = Stream.open(conn(:post, "/stream"))

      opts = fn fail ->
        [info: fn :go, _ -> fail.() end, disconnect: fn _ -> send(self(), :disconnected) end]
      end

      send(self(), :go)
      assert catch_throw(Stream.run(conn, opts.(fn -> throw(:ball) end))) == :ball
      assert_received :disconnected

      send(self(), :go)
      assert catch_exit(Stream.run(conn, opts.(fn -> exit(:gone) end))) == :gone
      assert_received :disconnected
    end

    test "a raise in :disconnect after a callback raised does not replace the first error" do
      {:ok, conn} = Stream.open(conn(:post, "/stream"))
      send(self(), :go)

      log =
        capture_log(fn ->
          assert_raise RuntimeError, "boom", fn ->
            Stream.run(conn,
              info: fn :go, _ -> raise "boom" end,
              disconnect: fn _ -> raise "cleanup failed" end
            )
          end
        end)

      assert log =~ "cleanup failed"
    end
  end

  describe "server shutdown" do
    # Starts the stream the way Thousand Island does: in a process that traps
    # exits, started by a supervisor-like parent. The stream's process stays
    # alive after run/2 returns, so only the loop can have ended the stream.
    defp start_supervised_stream(opts) do
      test = self()

      parent =
        spawn(fn ->
          stream =
            spawn_link(fn ->
              Process.flag(:trap_exit, true)
              {:ok, conn} = Stream.open(conn(:post, "/stream"))
              send(test, {:connected, self()})
              final = Stream.run(conn, opts)
              send(test, {:stream_done, self(), final})

              receive do
                msg -> send(test, {:left_in_mailbox, msg})
              end

              Process.sleep(:infinity)
            end)

          send(test, {:stream, stream})
          Process.sleep(:infinity)
        end)

      assert_receive {:stream, stream}, 1_000
      assert_receive {:connected, ^stream}, 1_000

      on_exit(fn ->
        Process.exit(stream, :kill)
        Process.exit(parent, :kill)
      end)

      {parent, stream}
    end

    test "the parent's exit ends the stream, runs :disconnect once and is left for the adapter" do
      test = self()

      log =
        capture_log(fn ->
          {parent, stream} =
            start_supervised_stream(
              info: fn msg, conn ->
                send(test, {:info, msg})
                conn
              end,
              disconnect: fn _conn -> send(test, :disconnected) end
            )

          Process.exit(parent, :shutdown)

          assert_receive {:stream_done, ^stream, _conn}, 1_000
          assert_receive {:left_in_mailbox, {:EXIT, ^parent, :shutdown}}, 1_000
          assert Process.alive?(stream)
        end)

      assert_received :disconnected
      refute_received :disconnected
      refute_received {:info, _}
      refute log =~ "unhandled message"
    end

    test "an exit from a process the application linked to still reaches :info" do
      test = self()

      {_parent, stream} =
        start_supervised_stream(
          info: fn
            :link, conn ->
              spawn_link(fn -> exit(:shutdown) end)
              conn

            :stop, conn ->
              {:halt, conn}

            msg, conn ->
              send(test, {:info, msg})
              conn
          end,
          disconnect: fn _conn -> send(test, :disconnected) end
        )

      send(stream, :link)
      assert_receive {:info, {:EXIT, _linked, :shutdown}}, 1_000
      refute_received {:stream_done, ^stream, _conn}
      refute_received :disconnected

      send(stream, :stop)
      assert_receive {:stream_done, ^stream, _conn}, 1_000
      assert_received :disconnected
    end
  end

  describe "a write that fails because the client has gone" do
    defp closed_conn,
      do: %{conn(:post, "/stream") | state: :chunked, adapter: {ClosedAdapter, self()}}

    defp write(conn) do
      conn = Dstar.patch_signals(conn, %{a: 1})
      send(self(), :ran_after_write)
      conn
    end

    test "in :info ends the stream, runs :disconnect once and raises nothing" do
      send(self(), :go)

      log =
        capture_log(fn ->
          conn =
            Stream.run(closed_conn(),
              info: fn :go, conn -> write(conn) end,
              disconnect: fn conn -> send(self(), {:disconnected, conn.state}) end
            )

          assert conn.state == :chunked
        end)

      assert_received {:disconnected, :chunked}
      refute_received {:disconnected, _}
      refute_received :ran_after_write
      refute log =~ "[error]"
      refute log =~ "[warning]"
    end

    test "in :connect ends the stream before the loop and runs :disconnect once" do
      send(self(), :go)

      capture_log(fn ->
        Stream.run(closed_conn(),
          connect: &write/1,
          info: fn msg, _conn -> flunk("the loop ran and got #{inspect(msg)}") end,
          disconnect: fn _conn -> send(self(), :disconnected) end
        )
      end)

      assert_received :disconnected
      refute_received :disconnected
      refute_received :ran_after_write
    end

    test "in :replaced runs :disconnect once and ends the stream normally" do
      scope = make_ref()
      parent = self()

      old =
        start_holder({scope, "tab-gone-replaced"},
          # The client left before the takeover: the farewell write fails.
          replaced: fn _msg, conn -> write(%{conn | adapter: {ClosedAdapter, parent}}) end,
          disconnect: fn conn -> send(parent, {:old_disconnected, conn.adapter}) end
        )

      capture_log(fn ->
        assert {:ok, _new} = Stream.open(keyed_conn("tab-gone-replaced"), key: scope)
        assert_receive {:stream_done, ^old, %Plug.Conn{adapter: {ClosedAdapter, ^parent}}}
      end)

      assert_received {:old_disconnected, {ClosedAdapter, ^parent}}
      refute_received {:old_disconnected, _}
      assert Process.alive?(old)
    end

    test "in :disconnect is not an error, after a halt or after a crash" do
      send(self(), :halt)

      log =
        capture_log(fn ->
          assert %Plug.Conn{} =
                   Stream.run(closed_conn(),
                     info: fn :halt, conn -> {:halt, conn} end,
                     disconnect: &write/1
                   )

          send(self(), :crash)

          assert_raise RuntimeError, "boom", fn ->
            Stream.run(closed_conn(),
              # The first stream's failed write left its {:probe, _} here.
              info: fn
                :crash, _conn -> raise "boom"
                {:probe, _}, conn -> conn
              end,
              disconnect: &write/1
            )
          end
        end)

      refute_received :ran_after_write
      refute log =~ "[error]"
    end

    test "for another reason is re-raised after :disconnect, as before" do
      defmodule TimeoutAdapter do
        def chunk(_state, _data), do: {:error, :etimedout}
      end

      send(self(), :go)
      conn = %{conn(:post, "/stream") | state: :chunked, adapter: {TimeoutAdapter, nil}}

      assert_raise RuntimeError, "Failed to send SSE event: :etimedout", fn ->
        Stream.run(conn,
          info: fn :go, conn -> write(conn) end,
          disconnect: fn _conn -> send(self(), :disconnected) end
        )
      end

      assert_received :disconnected
    end
  end

  describe "liveness probe" do
    test "steady non-writing messages do not postpone the probe (audit A4)" do
      parent = self()

      stream =
        Task.async(fn ->
          conn = %{conn(:post, "/stream") | state: :chunked, adapter: {ClosedAdapter, parent}}
          # A message is always waiting: each :noise handled queues the next.
          # Before the fix, every message postponed the probe, so this stream
          # never ended.
          send(self(), :noise)

          Stream.run(conn,
            idle_check: 20,
            info: fn :noise, conn ->
              send(self(), :noise)
              conn
            end,
            disconnect: fn _conn -> send(parent, :disconnected) end
          )

          receive do
            :noise -> :noise_still_queued
          after
            0 -> :mailbox_empty
          end
        end)

      # Task.await's 5 s default only stops a stream that never probes from
      # hanging the suite.
      assert Task.await(stream) == :noise_still_queued
      assert_received {:probe, ": \n\n"}
      assert_received :disconnected
    end

    test "rejects non-positive or non-integer :idle_check and releases any claimed key" do
      for bad <- [0, -10, nil, "50"] do
        key = make_ref()
        {:ok, conn} = Stream.open(keyed_conn("tab-bad-idle"), key: key)

        assert_raise ArgumentError, ~r/:idle_check must be a positive integer/, fn ->
          Stream.run(conn, idle_check: bad)
        end

        assert StreamRegistry.owner({key, "tab-bad-idle"}) == :error
      end
    end

    test "rejects an unknown option, releases any claimed key and runs no callback" do
      key = make_ref()
      {:ok, conn} = Stream.open(keyed_conn("tab-typo"), key: key)
      called = fn _conn -> flunk("no callback may run") end

      assert_raise ArgumentError, ~r|Dstar.Stream.run/2 does not accept :idle_chek|, fn ->
        Stream.run(conn, idle_chek: 50, connect: called, disconnect: called)
      end

      assert StreamRegistry.owner({key, "tab-typo"}) == :error
    end

    test "releases the original claim even when :info returns a conn without claim metadata" do
      key = make_ref()
      {:ok, conn} = Stream.open(keyed_conn("tab-stripped"), key: key)
      send(self(), :stop)

      Stream.run(conn,
        info: fn :stop, conn -> {:halt, %{conn | private: %{}}} end,
        disconnect: fn final -> send(self(), {:disconnected, final.private}) end
      )

      assert_received {:disconnected, private}
      assert private == %{}
      assert StreamRegistry.owner({key, "tab-stripped"}) == :error
    end

    test "recognizes takeover against the original claim even if a callback strips conn.private" do
      scope = make_ref()
      key = {scope, "tab-stripped-takeover"}
      parent = self()

      old =
        start_holder(key,
          connect: fn conn -> %{conn | private: %{}} end,
          replaced: fn msg, conn ->
            send(parent, {:replaced, msg, conn.private})
            conn
          end,
          disconnect: fn conn -> send(parent, {:disconnected, conn.private}) end
        )

      assert {:ok, new} = Stream.open(keyed_conn("tab-stripped-takeover"), key: scope)
      assert_receive {:replaced, {:EXIT, _pid, :replaced}, private}
      assert private == %{}
      assert_receive {:disconnected, ^private}
      assert_receive {:stream_done, ^old, _conn}
      assert {:ok, ^parent, _claim} = StreamRegistry.owner(key)
      ref = Process.monitor(old)
      refute_receive {:DOWN, ^ref, :process, ^old, _}, 150
      StreamRegistry.release(new)
    end
  end
end
