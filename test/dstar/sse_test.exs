defmodule Dstar.SSETest do
  use ExUnit.Case, async: true
  import Plug.Test

  alias Dstar.SSE

  # Raw SSE bytes accumulated on a chunked test conn.
  defp sent_frame(conn) do
    {_adapter, state} = conn.adapter
    state.chunks
  end

  # True if a blank line appears before the terminating "\n\n" — i.e. a value
  # broke out of its field and would dispatch a forged event. EventSource
  # splits on CR, LF, or CRLF (WHATWG spec).
  defp forged_dispatch?(frame) do
    frame
    |> String.replace_suffix("\n\n", "")
    |> String.split(["\r\n", "\r", "\n"])
    |> Enum.any?(&(&1 == ""))
  end

  describe "format_event/3 and send_event/4" do
    for {name, type, data, opts, expected} <- [
          {"basic", "e", ["x"], [], "event: e\ndata: x\n\n"},
          {"empty data", "e", [], [], "event: e\n\n"},
          {"multiple lines", "e", ["a", "b"], [], "event: e\ndata: a\ndata: b\n\n"},
          {"binary data", "e", "a\nb", [], "event: e\ndata: a\ndata: b\n\n"},
          {"nil type", nil, ["x"], [], "data: x\n\n"},
          {"id and retry", "e", ["x"], [event_id: "id\r1", retry: 5000],
           "event: e\nid: id1\nretry: 5000\ndata: x\n\n"},
          {"default retry", "e", ["x"], [retry: 1000], "event: e\ndata: x\n\n"},
          {"embedded line breaks", "e\r\revent: f", ["x\r\rdata: y"], [event_id: "i\nj"],
           "event: eevent: f\nid: ij\ndata: x\ndata: \ndata: data: y\n\n"}
        ] do
      test "#{name}" do
        type = unquote(type)
        data = unquote(data)
        opts = unquote(opts)
        expected = unquote(expected)
        assert SSE.format_event(type, data, opts) == expected
        conn = conn(:get, "/") |> SSE.start()
        assert {:ok, %{resp_body: ^expected}} = SSE.send_event(conn, type, data, opts)
      end
    end
  end

  describe "datastar_data/1" do
    test "multi-line keys repeat the key on every line" do
      assert SSE.datastar_data([{"elements", "<a>\r\n<b>\r<c>"}, {"signals", "{\n}"}]) ==
               ["elements <a>", "elements <b>", "elements <c>", "signals {", "signals }"]
    end

    test "every other key is single-valued and loses its line terminators" do
      assert SSE.datastar_data([{"selector", "#a\r\nelements <img>"}, {"newKey", "x\ny"}]) ==
               ["selector #aelements <img>", "newKey xy"]
    end

    test "splits a data value containing CR/LF into separate data lines (S1)" do
      # A data: field cannot contain a line terminator; an embedded CR, LF,
      # or CRLF must start a new data: line so it cannot inject a blank line
      # or a forged field into the stream.
      result = SSE.format_event("e", ["a\rb\nc\r\nd"])

      refute result =~ "\r"
      assert result == "event: e\ndata: a\ndata: b\ndata: c\ndata: d\n\n"
    end

    test "a CR-laden data value cannot inject a blank line (S1)" do
      result = SSE.format_event("e", ["x\r\revent: forged"])

      refute result =~ "\r"
      refute forged_dispatch?(result)
    end
  end

  describe "start/1" do
    test "starts a chunked 200 response with the required SSE headers" do
      conn = conn(:get, "/sse") |> SSE.start()
      assert conn.state == :chunked
      assert conn.status == 200
      headers = Map.new(conn.resp_headers)

      assert headers["cache-control"] == "no-cache"
      # Connection header is intentionally NOT set — forbidden in HTTP/2
      # (RFC 9113 §8.2.2). See the SSE.start/1 docs.
      refute Map.has_key?(headers, "connection")
      assert headers["content-type"] =~ "text/event-stream"
    end
  end

  describe "control-field frame injection (S1)" do
    test "event_id cannot inject a forged frame" do
      conn = conn(:post, "/t") |> SSE.start()

      conn =
        SSE.send_event!(conn, "evt", ["data"],
          event_id: "1\r\revent: datastar-patch-signals\rdata: signals {\"isAdmin\":true}"
        )

      frame = sent_frame(conn)
      refute frame =~ "\r"
      refute forged_dispatch?(frame)
    end

    test "retry cannot inject a forged frame" do
      conn = conn(:post, "/t") |> SSE.start()
      conn = SSE.send_event!(conn, "evt", ["data"], retry: "5000\r\revent: forged")

      frame = sent_frame(conn)
      refute frame =~ "\r"
      refute forged_dispatch?(frame)
    end

    test "format_event strips line breaks from the event type" do
      result = SSE.format_event("evt\r\revent: forged", ["data"])

      refute result =~ "\r"
      refute forged_dispatch?(result)
    end

    test "send_event strips line breaks from the event type" do
      conn = conn(:post, "/t") |> SSE.start()
      conn = SSE.send_event!(conn, "evt\r\revent: forged", ["data"])

      frame = sent_frame(conn)
      refute frame =~ "\r"
      refute forged_dispatch?(frame)
    end
  end

  describe "send_event/4" do
    # Per the Datastar SDK ADR, `retry:` is emitted only when it differs from
    # the SDK default of 1000. The official Go golden suite asserts this.
    test "omits retry when it equals the Datastar default of 1000" do
      conn = conn(:post, "/test") |> SSE.start()

      {:ok, result} = SSE.send_event(conn, "test-event", ["data"], retry: 1000)
      assert result.resp_body == "event: test-event\ndata: data\n\n"
    end

    # Documents the known consequence of the rule above: EventSource persists
    # the reconnection time, so an elevated retry cannot be lowered back to
    # the default — the field is omitted rather than re-sent.
    test "retry: 1000 does not reset a previously elevated retry" do
      conn = conn(:post, "/test") |> SSE.start()

      {:ok, conn} = SSE.send_event(conn, "a", ["x"], retry: 5000)
      {:ok, result} = SSE.send_event(conn, "b", ["y"], retry: 1000)

      assert result.resp_body ==
               "event: a\nretry: 5000\ndata: x\n\n" <> "event: b\ndata: y\n\n"
    end

    test "omits retry when none is given" do
      conn = conn(:post, "/test") |> SSE.start()

      {:ok, result} = SSE.send_event(conn, "test-event", ["data"])
      refute result.resp_body =~ "retry:"
    end

    test "includes retry when set to non-default value" do
      conn = conn(:post, "/test") |> SSE.start()

      {:ok, result} = SSE.send_event(conn, "test-event", ["data"], retry: 5000)
      assert result.resp_body == "event: test-event\nretry: 5000\ndata: data\n\n"
    end
  end

  describe "a write that fails" do
    # SSE starts, then every write fails with the reason the adapter gives.
    defmodule FailingAdapter do
      def send_chunked(reason, _status, _headers), do: {:ok, nil, reason}
      def chunk(reason, _data), do: {:error, reason}
    end

    defp failing_conn(reason), do: %{conn(:post, "/test") | adapter: {FailingAdapter, reason}}

    # What Bandit returns from chunk/2 once the client has gone: Bandit.Logger's
    # @client_closure_errors. Cowboy never returns an error from chunk/2.
    @client_gone [:closed, :enotconn, :einval, :econnaborted, :econnreset]

    test "raises ClientGoneError, carrying the conn, when the client has gone" do
      for reason <- @client_gone do
        conn = failing_conn(reason) |> SSE.start()

        error =
          assert_raise SSE.ClientGoneError, fn -> SSE.send_event!(conn, "e", "x") end

        assert error.reason == reason
        assert error.conn == conn

        error =
          assert_raise SSE.ClientGoneError, fn ->
            Dstar.patch_signals(failing_conn(reason), %{a: 1})
          end

        assert error.reason == reason
        assert error.conn.state == :chunked
      end
    end

    test "raises RuntimeError as before for any other reason" do
      for reason <- [:etimedout, {:timeout, ""}, "Timeout waiting for space in the send_window"] do
        message = "Failed to send SSE event: #{inspect(reason)}"

        assert_raise RuntimeError, message, fn ->
          failing_conn(reason) |> SSE.start() |> SSE.send_event!("e", "x")
        end

        assert_raise RuntimeError, message, fn ->
          Dstar.patch_signals(failing_conn(reason), %{a: 1})
        end
      end
    end

    test "send_event/4 still returns the adapter's error" do
      conn = failing_conn(:closed) |> SSE.start()
      assert SSE.send_event(conn, "e", "x") == {:error, :closed}
    end

    # Bandit and Cowboy log an exception that reaches them only when its
    # Plug.Exception status is a 5xx, so a plain controller that lets it
    # escape logs no crash either.
    test "ClientGoneError is not a server error to Plug adapters" do
      error = %SSE.ClientGoneError{reason: :closed, conn: failing_conn(:closed)}

      refute Plug.Exception.status(error) in 500..599
      assert Exception.message(error) =~ ":closed"
      refute inspect(error) =~ "Plug.Conn"
    end
  end

  describe "check_connection/1" do
    test "returns {:ok, conn} for a valid chunked connection" do
      conn =
        conn(:post, "/test")
        |> SSE.start()

      assert {:ok, %Plug.Conn{state: :chunked}} = SSE.check_connection(conn)
    end

    test "returns {:error, conn} for a non-chunked connection" do
      conn = conn(:post, "/test")

      assert {:error, %Plug.Conn{}} = SSE.check_connection(conn)
    end
  end

  describe "Datastar fast path" do
    test "format_datastar/3 emits exactly the bytes of format_event(datastar_data(...))" do
      pieces = ["a", "", "\n", "\r", "\r\n", "\n\n", " x ", "<div>", "é"]

      for _ <- 1..300 do
        value = fn ->
          Enum.map_join(1..Enum.random(0..6)//1, "", fn _ -> Enum.random(pieces) end)
        end

        fields = [
          {"selector", value.()},
          {"mode", value.()},
          {"elements", value.()},
          {"signals", value.()}
        ]

        opts = [event_id: Enum.random([nil, value.()]), retry: Enum.random([nil, 1000, 2500])]
        type = Enum.random(["datastar-patch-elements", "ev" <> value.()])

        assert Dstar.SSE.format_datastar(type, fields, opts) ==
                 Dstar.SSE.format_event(type, Dstar.SSE.datastar_data(fields), opts)
      end
    end
  end
end
