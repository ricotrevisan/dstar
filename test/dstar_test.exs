defmodule DstarTest do
  use ExUnit.Case, async: true

  import Plug.Test
  import Dstar.Test

  # Nested so the atom exists for decode_module and the encoded segment is
  # deterministic: DstarTest.MyApp.CounterView -> "dstar_test-my_app-counter_view"
  defmodule MyApp.CounterView do
  end

  # ── Connection lifecycle ─────────────────────────────────────────────

  describe "start/1" do
    test "opens a chunked SSE response with SSE headers" do
      conn = Dstar.start(conn(:get, "/ds"))

      assert conn.status == 200
      assert conn.state == :chunked

      assert Plug.Conn.get_resp_header(conn, "content-type") == [
               "text/event-stream; charset=utf-8"
             ]

      assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-cache"]
    end
  end

  describe "automatic SSE startup" do
    test "the first patch opens the same response as start/1 and subsequent patches append" do
      signals = &Dstar.patch_signals(&1, %{count: 1}, event_id: "first")
      elements = &Dstar.patch_elements(&1, "<p>1</p>", selector: "#result", retry: 2000)

      for {first, second} <- [{signals, elements}, {elements, signals}] do
        explicit = conn(:post, "/") |> Dstar.start() |> first.() |> second.()
        auto = conn(:post, "/") |> first.() |> second.()

        assert auto.state == :chunked
        assert auto.status == 200
        assert auto.resp_headers == explicit.resp_headers
        assert auto.resp_body == explicit.resp_body
        assert length(sse_events(auto)) == 2
      end
    end

    test "script helpers can start a response with a preset 200 status" do
      result = conn(:post, "/") |> Plug.Conn.put_status(200) |> Dstar.execute_script("notify()")
      assert result.state == :chunked
      assert result.resp_body =~ "notify()"
    end

    test "does not replace a halted, non-200, prepared or sent response" do
      for conn <- [
            Plug.Conn.halt(conn(:post, "/")),
            Plug.Conn.put_status(conn(:post, "/"), 403),
            Plug.Conn.resp(conn(:post, "/"), 200, "prepared"),
            Plug.Conn.send_resp(conn(:post, "/"), 503, "unavailable")
          ] do
        assert_raise ArgumentError, fn -> Dstar.patch_signals(conn, %{count: 1}) end
      end
    end

    test "a frame encoding error does not commit a response" do
      conn = Plug.Conn.register_before_send(conn(:post, "/"), fn _ -> flunk("sent headers") end)

      assert_raise Protocol.UndefinedError, fn ->
        Dstar.patch_signals(conn, %{}, event_id: %{})
      end
    end

    test "raw events still require an explicit start" do
      assert_raise ArgumentError, fn -> Dstar.SSE.send_event(conn(:get, "/"), "custom", "x") end
    end
  end

  describe "check_connection/1" do
    test "reports an open chunked stream" do
      conn = Dstar.start(conn(:get, "/ds"))

      assert {:ok, _conn} = Dstar.check_connection(conn)
    end

    test "reports a closed stream when the adapter refuses the chunk" do
      assert {:error, _conn} = Dstar.check_connection(conn(:get, "/ds"))
    end
  end

  # ── Signals ──────────────────────────────────────────────────────────

  describe "fetch_signals/2" do
    test "parses a JSON object body and returns the updated conn" do
      conn =
        conn(:post, "/ds", ~s({"count": 1}))
        |> Plug.Conn.put_req_header("content-type", "application/json")

      assert {:ok, %{"count" => 1}, fetched} = Dstar.fetch_signals(conn)
      assert Dstar.read_signals(fetched) == %{"count" => 1}
    end

    test "reads GET signals from the datastar query parameter" do
      conn = conn(:get, "/ds?datastar=" <> URI.encode_www_form(~s({"q":"x"})))

      assert {:ok, %{"q" => "x"}, _conn} = Dstar.fetch_signals(conn)
    end

    test "reports malformed JSON instead of treating it as empty signals" do
      assert {:error, :malformed, _conn} = Dstar.fetch_signals(conn(:post, "/ds", "{"))
    end

    test "reports oversized payloads" do
      json = ~s({"a":1})

      assert {:error, :too_large, _conn} =
               Dstar.fetch_signals(conn(:post, "/ds", json), max_bytes: byte_size(json) - 1)
    end
  end

  describe "read_signals/1" do
    test "reads already-fetched body params" do
      conn = conn(:post, "/ds") |> Map.put(:body_params, %{"count" => 10})

      assert Dstar.read_signals(conn) == %{"count" => 10}
    end

    test "raises on unfetched GET query params" do
      assert_raise ArgumentError, fn -> Dstar.read_signals(conn(:get, "/ds")) end
    end
  end

  describe "patch_signals/2,3" do
    test "patches signals over SSE" do
      conn = conn(:get, "/ds") |> Dstar.start() |> Dstar.patch_signals(%{count: 42})

      assert_patched_signals(conn, %{count: 42})
    end
  end

  describe "nudge/2,3" do
    test "bumps a monotonic nudge value for the key" do
      conn = conn(:get, "/ds") |> Dstar.start() |> Dstar.nudge("posts")

      assert is_integer(get_in(patched_signals(conn), ~w(nudges posts)))
    end
  end

  # ── Elements ─────────────────────────────────────────────────────────

  describe "patch_elements/2,3" do
    test "targets the given selector" do
      conn =
        conn(:get, "/ds")
        |> Dstar.start()
        |> Dstar.patch_elements(~s(<span id="count">42</span>), selector: "#count")

      assert_patched_element(conn, "#count")
    end

    test "with no selector targets the element's id" do
      conn =
        conn(:get, "/ds")
        |> Dstar.start()
        |> Dstar.patch_elements(~s(<span id="count">42</span>))

      assert_patched_element(conn, "#count")
    end
  end

  describe "remove_elements/2,3" do
    test "removes by selector" do
      conn = conn(:get, "/ds") |> Dstar.start() |> Dstar.remove_elements("#old-item")

      assert_patched_element(conn, "#old-item")
    end
  end

  describe "append_elements/3,4" do
    test "appends into the container" do
      conn =
        conn(:get, "/ds")
        |> Dstar.start()
        |> Dstar.append_elements(~s(<li id="post-1">post</li>), "#posts")

      assert_patched_element(conn, "#posts")
      assert conn.resp_body =~ ~s(<li id="post-1">post</li>)
    end
  end

  describe "upsert_elements/2,3" do
    test "morphs the element matching the html id" do
      conn =
        conn(:get, "/ds")
        |> Dstar.start()
        |> Dstar.upsert_elements(~s(<li id="post-2">edited</li>))

      assert_patched_element(conn, "#post-2")
    end
  end

  describe "reserved options on remove_elements, append_elements and upsert_elements" do
    test "raise for :selector and :mode instead of changing the operation" do
      html = ~s(<li id="post-1">post</li>)

      for opts <- [[selector: "body"], [mode: :inner]],
          call <- [
            fn conn -> Dstar.remove_elements(conn, "#old-item", opts) end,
            fn conn -> Dstar.append_elements(conn, html, "#posts", opts) end,
            fn conn -> Dstar.upsert_elements(conn, html, opts) end
          ] do
        assert_raise ArgumentError, ~r/does not accept .* Use Dstar\.Elements\.patch\/3/, fn ->
          call.(conn(:get, "/ds"))
        end
      end
    end

    test "still pass event metadata through" do
      conn =
        conn(:get, "/ds")
        |> Dstar.remove_elements("#old-item", event_id: "e1")
        |> Dstar.append_elements(~s(<li id="post-1">post</li>), "#posts", event_id: "e2")
        |> Dstar.upsert_elements(~s(<li id="post-1">edited</li>), event_id: "e3")

      assert conn.resp_body =~ "id: e1\ndata: selector #old-item\ndata: mode remove\n"
      assert conn.resp_body =~ "id: e2\ndata: selector #posts\ndata: mode append\n"
      assert conn.resp_body =~ ~s(id: e3\ndata: elements <li id="post-1">edited</li>\n)
    end
  end

  describe ":view_transition_selector on the element functions" do
    @row ~s(<li id="post-1">post</li>)
    @transition "data: useViewTransition true\ndata: viewTransitionSelector #main\n"

    defp element_calls(opts) do
      [
        {&Dstar.patch_elements(&1, @row, [selector: "#posts"] ++ opts),
         &Dstar.Elements.format_patch(@row, [selector: "#posts"] ++ &1)},
        {&Dstar.remove_elements(&1, "#post-1", opts),
         &Dstar.Elements.format_remove("#post-1", &1)},
        {&Dstar.append_elements(&1, @row, "#posts", opts),
         &Dstar.Elements.format_patch(@row, [selector: "#posts", mode: :append] ++ &1)},
        {&Dstar.upsert_elements(&1, @row, opts), &Dstar.Elements.format_patch(@row, &1)}
      ]
    end

    test "sends the selector with use_view_transitions: true, as the formatted event does" do
      opts = [use_view_transitions: true, view_transition_selector: "#main"]

      for {send, format} <- element_calls(opts) do
        event = send.(conn(:get, "/ds")).resp_body

        assert event == format.(opts)
        assert event =~ @transition
      end
    end

    test "sends neither line without use_view_transitions: true" do
      opts = [view_transition_selector: "#main"]

      for {send, format} <- element_calls(opts) do
        assert send.(conn(:get, "/ds")).resp_body == format.([])
      end
    end
  end

  # ── Scripts ──────────────────────────────────────────────────────────

  describe "execute_script/2,3" do
    test "appends the script to the client" do
      conn = conn(:get, "/ds") |> Dstar.start() |> Dstar.execute_script("alert('Hello!')")

      assert conn.resp_body =~ "alert('Hello!')"
    end
  end

  describe "redirect/2,3" do
    test "follows the same-origin default policy" do
      conn = conn(:get, "/ds") |> Dstar.start() |> Dstar.redirect("/workspaces")

      assert conn.resp_body =~ "location.href"
      assert conn.resp_body =~ "/workspaces"
    end

    test "rejects off-origin destinations unless external: true" do
      started = Dstar.start(conn(:get, "/ds"))

      assert_raise ArgumentError, fn -> Dstar.redirect(started, "https://evil.example/x") end

      allowed = Dstar.redirect(started, "https://ok.example/docs", external: true)
      assert allowed.resp_body =~ "https://ok.example/docs"
    end
  end

  describe "console_log/2,3" do
    test "logs to the browser console" do
      conn = conn(:get, "/ds") |> Dstar.start() |> Dstar.console_log("Debug info")

      assert conn.resp_body =~ "console.log"
      assert conn.resp_body =~ "Debug info"
    end
  end

  # ── Actions ──────────────────────────────────────────────────────────

  describe "action verb helpers" do
    test "post/2 builds the documented route segment" do
      assert Dstar.post(MyApp.CounterView, "increment") ==
               ~s|@post("/ds/dstar_test-my_app-counter_view/increment")|
    end

    test "dynamic event form percent-encodes the module signal in the browser" do
      assert Dstar.post("save") =~ "encodeURIComponent"
    end
  end

  # ── Streams ──────────────────────────────────────────────────────────

  describe "start_stream/2,3" do
    test "falls back to an ordinary SSE stream when no tabId is present" do
      conn = Dstar.start_stream(conn(:get, "/stream"), make_ref())

      assert conn.status == 200
      assert conn.state == :chunked
      assert conn.private[:dstar_stream_claim] == nil
    end

    test "responds 413 when signals exceed max_bytes" do
      conn = Dstar.start_stream(conn(:post, "/stream", ~s({"a":1})), :scope, max_bytes: 3)

      assert conn.status == 413
      assert conn.halted
    end
  end
end
