defmodule Dstar.Utility.StreamRegistryTest do
  use ExUnit.Case, async: false

  import Plug.Test

  alias Dstar.Utility.StreamRegistry

  # Longer than the registry's 100 ms grace period (test_helper.exs): a holder
  # still alive after this was not killed. Waiting for the kill itself uses
  # assert_receive's default, because on a busy machine the timer fires late.
  @grace_wait 250

  defp worker(fun) do
    pid = spawn(fun)
    on_exit(fn -> Process.exit(pid, :kill) end)
    pid
  end

  # A holder with a callback traps exits and responds only to its own generation.
  defp holder(key, on_replaced \\ nil) do
    parent = self()

    pid =
      worker(fn ->
        if on_replaced, do: Process.flag(:trap_exit, true)
        :ok = StreamRegistry.replace_and_register(key)
        claim = owner_claim(key, self())
        send(parent, {:claimed, self(), claim})

        if on_replaced do
          receive do
            {:EXIT, _registry, {:replaced, ^claim}} -> on_replaced.(parent)
          end
        end

        Process.sleep(:infinity)
      end)

    assert_receive {:claimed, ^pid, claim}, 1_000
    {pid, claim}
  end

  defp with_suspended_registry(fun) do
    registry = Process.whereis(StreamRegistry)
    :ok = :sys.suspend(registry)

    try do
      fun.()
    after
      :ok = :sys.resume(registry)
    end
  end

  # Returns once a call from `pid` is in the suspended registry's mailbox.
  # Waits as long as that takes; a call that never comes ends in ExUnit's
  # test timeout.
  defp await_queued_call(registry, pid) do
    {:messages, queued} = Process.info(registry, :messages)

    unless Enum.any?(queued, &match?({:"$gen_call", {^pid, _tag}, _request}, &1)) do
      Process.sleep(1)
      await_queued_call(registry, pid)
    end
  end

  defp owner_claim(key, pid) do
    case StreamRegistry.owner(key) do
      {:ok, ^pid, claim} -> claim
      other -> flunk("expected #{inspect(pid)} to own #{inspect(key)}, got: #{inspect(other)}")
    end
  end

  # Polls for up to 5 s, which only limits how long a broken test hangs.
  defp assert_no_owner(key, attempts \\ 500)
  defp assert_no_owner(key, 0), do: assert(StreamRegistry.owner(key) == :error)

  defp assert_no_owner(key, attempts) do
    case StreamRegistry.owner(key) do
      :error ->
        :ok

      _owner ->
        Process.sleep(10)
        assert_no_owner(key, attempts - 1)
    end
  end

  describe "linearizable claims" do
    test "a successful claim makes the caller the sole active owner" do
      key = {make_ref(), make_ref()}

      assert :ok = StreamRegistry.replace_and_register(key)
      claim = owner_claim(key, self())
      assert is_reference(claim)
    end

    test "claiming the same key twice from one process is idempotent" do
      key = {make_ref(), make_ref()}

      assert :ok = StreamRegistry.replace_and_register(key)
      claim = owner_claim(key, self())
      assert :ok = StreamRegistry.replace_and_register(key)
      assert owner_claim(key, self()) == claim
    end

    test "barrier-released contenders all have defined linearizable outcomes" do
      key = {make_ref(), make_ref()}
      parent = self()

      contenders =
        for _ <- 1..12 do
          worker(fn ->
            Process.flag(:trap_exit, true)

            receive do
              :claim -> :ok
            end

            result = StreamRegistry.replace_and_register(key)
            send(parent, {:claim_result, self(), result})

            receive do
              {:EXIT, _registry, {:replaced, claim}} ->
                StreamRegistry.unregister_self()
                send(parent, {:replaced, self(), claim})
                Process.sleep(:infinity)
            end
          end)
        end

      Enum.each(contenders, &send(&1, :claim))

      results =
        for _ <- contenders do
          assert_receive {:claim_result, pid, :ok}, 1_000
          pid
        end

      assert MapSet.new(results) == MapSet.new(contenders)
      assert {:ok, final_pid, final_claim} = StreamRegistry.owner(key)
      assert final_pid in results

      replaced =
        for _ <- 1..(length(contenders) - 1), into: MapSet.new() do
          assert_receive {:replaced, pid, _claim}, 1_000
          assert pid in results
          pid
        end

      assert MapSet.equal?(replaced, MapSet.new(contenders -- [final_pid]))
      assert {:ok, ^final_pid, ^final_claim} = StreamRegistry.owner(key)
    end

    test "different keys coexist" do
      key1 = {make_ref(), make_ref()}
      key2 = {make_ref(), make_ref()}
      {pid, claim1} = holder(key1)
      assert :ok = StreamRegistry.replace_and_register(key2)
      assert {:ok, ^pid, ^claim1} = StreamRegistry.owner(key1)
      claim2 = owner_claim(key2, self())
      assert is_reference(claim2)
    end
  end

  describe "generation-safe takeover" do
    test "a non-trapping holder exits and the new caller remains sole owner" do
      key = {make_ref(), make_ref()}
      {holder, old_claim} = holder(key)
      ref = Process.monitor(holder)

      assert :ok = StreamRegistry.replace_and_register(key)
      new_claim = owner_claim(key, self())
      assert_receive {:DOWN, ^ref, :process, ^holder, {:replaced, ^old_claim}}, 1_000
      assert owner_claim(key, self()) == new_claim
    end

    test "a trapping holder that ignores replacement is killed after the grace period" do
      key = {make_ref(), make_ref()}
      {holder, _} = holder(key, fn parent -> send(parent, {:replacement_received, self()}) end)
      ref = Process.monitor(holder)
      assert :ok = StreamRegistry.replace_and_register(key)
      new_claim = owner_claim(key, self())
      assert_receive {:replacement_received, ^holder}, 1_000
      assert_receive {:DOWN, ^ref, :process, ^holder, :killed}
      assert owner_claim(key, self()) == new_claim
    end

    test "another unreleased claim cannot suppress escalation" do
      key = {make_ref(), make_ref()}
      other_key = {make_ref(), make_ref()}

      {holder, _} =
        holder(key, fn parent ->
          :ok = StreamRegistry.replace_and_register(other_key)
          send(parent, {:claimed_other, self()})
        end)

      ref = Process.monitor(holder)
      assert :ok = StreamRegistry.replace_and_register(key)
      new_claim = owner_claim(key, self())
      assert_receive {:claimed_other, ^holder}, 1_000
      assert {:ok, ^holder, _other_claim} = StreamRegistry.owner(other_key)
      assert_receive {:DOWN, ^ref, :process, ^holder, :killed}
      assert owner_claim(key, self()) == new_claim
      assert_no_owner(other_key)
    end

    test "a trapping holder that releases is left alive" do
      key = {make_ref(), make_ref()}

      {holder, _} =
        holder(key, fn parent ->
          StreamRegistry.unregister_self()
          send(parent, {:released, self()})
        end)

      ref = Process.monitor(holder)
      assert :ok = StreamRegistry.replace_and_register(key)
      new_claim = owner_claim(key, self())
      assert_receive {:released, ^holder}, 1_000
      refute_receive {:DOWN, ^ref, :process, ^holder, _}, @grace_wait
      assert owner_claim(key, self()) == new_claim
    end

    test "an old conn releases only its generation, not a newer claim on the same process" do
      Process.flag(:trap_exit, true)

      scope = make_ref()
      key = {scope, "same-process"}
      old_conn = StreamRegistry.start_stream(stream_conn("same-process"), scope)
      assert %{claim: old_claim} = old_conn.private[:dstar_stream_claim]

      holder(key)
      assert_receive {:EXIT, _registry, {:replaced, ^old_claim}}, 1_000

      :ok = StreamRegistry.replace_and_register(key)
      new_claim = owner_claim(key, self())
      assert new_claim != old_claim

      assert :ok = StreamRegistry.release(old_conn)
      assert owner_claim(key, self()) == new_claim

      StreamRegistry.unregister_self()
    end

    test "a release queued immediately before escalation cannot kill a reused process" do
      key = {make_ref(), make_ref()}
      registry = Process.whereis(StreamRegistry)

      # The test sends the escalation itself, so that it is queued behind the
      # release however slow the machine is. The grace timer must not send
      # one first.
      :sys.replace_state(registry, &%{&1 | grace_ms: :timer.minutes(10)})
      on_exit(fn -> :sys.replace_state(registry, &%{&1 | grace_ms: 100}) end)

      {holder, old_claim} =
        holder(key, fn parent ->
          send(parent, {:ready_to_release, self()})

          receive do
            :release ->
              StreamRegistry.unregister_self()
              send(parent, {:released, self()})
          end
        end)

      assert :ok = StreamRegistry.replace_and_register(key)
      new_claim = owner_claim(key, self())
      assert_receive {:ready_to_release, ^holder}, 1_000

      with_suspended_registry(fn ->
        send(holder, :release)
        await_queued_call(registry, holder)
        send(registry, {:escalate, old_claim})
      end)

      assert_receive {:released, ^holder}, 1_000
      # A synchronous call drains the previously queued escalation first.
      assert owner_claim(key, self()) == new_claim
      assert Process.alive?(holder)

      # The same message kills a holder that has not released, so the holder
      # above was spared by its release, not because the message was ignored.
      stuck_key = {make_ref(), make_ref()}
      {stuck, stuck_claim} = holder(stuck_key, fn _parent -> :ok end)
      ref = Process.monitor(stuck)
      assert :ok = StreamRegistry.replace_and_register(stuck_key)
      send(registry, {:escalate, stuck_claim})
      assert_receive {:DOWN, ^ref, :process, ^stuck, :killed}
    end
  end

  describe "start options" do
    test "an option other than :grace_ms raises in the process that starts the registry" do
      registry = Process.whereis(StreamRegistry)

      for start <- [&StreamRegistry.start/1, &StreamRegistry.start_link/1] do
        assert_raise ArgumentError,
                     "Dstar.Utility.StreamRegistry.start_link/1 does not accept :grace. " <>
                       "Accepted options: :grace_ms.",
                     fn -> start.(grace: 100) end
      end

      assert Process.whereis(StreamRegistry) == registry
    end
  end

  describe "start_stream/2" do
    defp stream_conn(tab_id) do
      conn(:post, "/stream")
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Map.put(:body_params, %{"tabId" => tab_id})
    end

    test "claims a validated tabId before starting SSE" do
      scope = make_ref()
      conn = StreamRegistry.start_stream(stream_conn("6f1c9b3e-tab"), scope)

      assert conn.state == :chunked

      assert %{key: {^scope, "6f1c9b3e-tab"}, claim: claim} =
               conn.private[:dstar_stream_claim]

      assert owner_claim({scope, "6f1c9b3e-tab"}, self()) == claim
    end

    test "safely reads a raw object and threads the conn into SSE" do
      scope = make_ref()

      conn =
        conn(:post, "/stream", ~s({"tabId":"raw-tab"}))
        |> StreamRegistry.start_stream(scope)

      assert conn.state == :chunked
      assert conn.body_params == %{"tabId" => "raw-tab"}
      assert is_reference(owner_claim({scope, "raw-tab"}, self()))
    end

    test "a missing or invalid tabId uses the documented non-deduplicated path" do
      for signals <- [
            %{},
            %{"tabId" => ""},
            %{"tabId" => "   "},
            %{"tabId" => 42},
            %{"tabId" => true},
            %{"tabId" => ["a"]},
            %{"tabId" => %{"a" => 1}},
            %{"tabId" => String.duplicate("x", 65)}
          ] do
        scope = make_ref()
        conn = conn(:post, "/stream") |> Map.put(:body_params, signals)
        conn = StreamRegistry.start_stream(conn, scope)

        assert conn.state == :chunked
        refute Map.has_key?(conn.private, :dstar_stream_claim)
        assert :error = StreamRegistry.owner({scope, Map.get(signals, "tabId")})
      end
    end

    test "signal input errors return before registry claim or SSE" do
      for body <- ["{", "[]", "null"] do
        scope = make_ref()
        conn = conn(:post, "/stream", body) |> StreamRegistry.start_stream(scope)

        assert conn.status == 400
        assert conn.state == :sent
        assert conn.halted
      end

      scope = make_ref()

      conn =
        conn(:post, "/stream", ~s({"tabId":"too-long"}))
        |> StreamRegistry.start_stream(scope, max_bytes: 8)

      assert conn.status == 413
      assert conn.state == :sent
      assert conn.halted
    end

    test "a failed claim returns 503 without starting SSE" do
      registry = Process.whereis(StreamRegistry)
      :ok = GenServer.stop(registry)

      conn =
        try do
          StreamRegistry.start_stream(stream_conn("registry-down"), make_ref())
        after
          {:ok, _pid} = StreamRegistry.start(grace_ms: 100)
        end

      assert conn.status == 503
      assert conn.state == :sent
      assert conn.halted
      refute conn.state == :chunked

      refute Plug.Conn.get_resp_header(conn, "content-type") == [
               "text/event-stream; charset=utf-8"
             ]

      refute Map.has_key?(conn.private, :dstar_stream_claim)
    end

    test "a stalled coordinator times out and fails closed with 503 without leaking a claim" do
      scope = make_ref()

      conn =
        with_suspended_registry(fn ->
          StreamRegistry.start_stream(stream_conn("stalled-tab"), scope, claim_timeout: 50)
        end)

      assert conn.status == 503
      assert conn.state == :sent
      assert conn.halted
      refute Map.has_key?(conn.private, :dstar_stream_claim)
      assert StreamRegistry.owner({scope, "stalled-tab"}) == :error
    end

    test "rejects invalid :claim_timeout" do
      for bad <- [0, -1, nil, "5000"] do
        assert_raise ArgumentError, ~r/:claim_timeout must be a positive integer/, fn ->
          StreamRegistry.start_stream(stream_conn("tab-1"), make_ref(), claim_timeout: bad)
        end
      end
    end
  end

  describe "tab_id/1" do
    test "returns a validated id from fetched signals" do
      assert StreamRegistry.tab_id(%{"tabId" => "tab-1"}) == "tab-1"

      for bad <- ["", "  ", 42, nil, String.duplicate("x", 65)] do
        assert StreamRegistry.tab_id(%{"tabId" => bad}) == nil
      end
    end
  end

  describe "coordinator robustness" do
    test "a stray message does not crash the coordinator or drop claims" do
      key = {make_ref(), :stray}
      assert :ok = StreamRegistry.replace_and_register(key)
      registry = Process.whereis(Dstar.Utility.StreamRegistry)

      send(registry, :unexpected)

      assert Process.whereis(Dstar.Utility.StreamRegistry) == registry
      assert {:ok, pid, _claim} = StreamRegistry.owner(key)
      assert pid == self()
      StreamRegistry.unregister_self()
    end

    test "unregister_self/0 releases only the caller's claims, without scanning others" do
      parent = self()

      holder =
        worker(fn ->
          for i <- 1..5_000, do: :ok = StreamRegistry.replace_and_register({:other, i})
          send(parent, :claimed)
          receive do: (:stop -> StreamRegistry.unregister_self())
          send(parent, :released)
        end)

      assert_receive :claimed, 5_000
      mine = [{make_ref(), :a}, {make_ref(), :b}]
      for key <- mine, do: :ok = StreamRegistry.replace_and_register(key)

      registry = Process.whereis(Dstar.Utility.StreamRegistry)
      {:reductions, before} = Process.info(registry, :reductions)
      for _ <- 1..100, do: StreamRegistry.unregister_self()
      {:reductions, after_calls} = Process.info(registry, :reductions)

      # A scan of 5,000 claims costs far more than this per call.
      assert after_calls - before < 100 * 1_000

      for key <- mine, do: assert(StreamRegistry.owner(key) == :error)
      assert {:ok, ^holder, _claim} = StreamRegistry.owner({:other, 1})

      send(holder, :stop)
      assert_receive :released, 5_000
      assert StreamRegistry.owner({:other, 5_000}) == :error
      assert %{owned: owned, claims: claims} = :sys.get_state(registry)
      refute Map.has_key?(owned, holder)
      refute Enum.any?(claims, fn {_token, claim} -> claim.pid == holder end)
    end
  end
end
