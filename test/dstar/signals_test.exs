defmodule Dstar.SignalsTest do
  use ExUnit.Case, async: true
  import Plug.Test

  alias Dstar.{Signals, SSE}

  defmodule SequencedAdapter do
    def read_req_body({test_pid, [{tag, chunk} | rest], reads}, opts)
        when tag in [:ok, :more] do
      send(test_pid, {:sequenced_read, reads, opts})
      {tag, chunk, {test_pid, rest, reads + 1}}
    end

    def read_req_body({test_pid, [{:error, reason} | _rest], reads}, opts) do
      send(test_pid, {:sequenced_read, reads, opts})
      {:error, reason}
    end
  end

  # Helper to create a chunked SSE conn
  defp chunked_conn do
    conn(:post, "/test")
    |> SSE.start()
  end

  describe "frame safety (S1)" do
    test "carriage returns in signal values stay JSON-escaped and never reach the wire" do
      frame = Signals.format_patch(%{name: "a\rb\nc"})

      # Jason escapes control chars, so no raw CR/LF can break the SSE frame.
      refute frame =~ "\r"

      blank_before_terminator? =
        frame
        |> String.replace_suffix("\n\n", "")
        |> String.split(["\r\n", "\r", "\n"])
        |> Enum.any?(&(&1 == ""))

      refute blank_before_terminator?
    end
  end

  describe "fetch/2" do
    test "accepts JSON objects from GET and DELETE query params" do
      for method <- [:get, :delete] do
        conn = conn(method, "/?datastar=" <> URI.encode_www_form(~s({"count":42})))

        assert {:ok, %{"count" => 42}, fetched_conn} = Signals.fetch(conn)
        assert is_map(fetched_conn.query_params)
      end
    end

    test "returns an empty map when no signals are present" do
      assert {:ok, %{}, _conn} = Signals.fetch(conn(:get, "/"))
      assert {:ok, %{}, _conn} = Signals.fetch(conn(:post, "/", ""))
    end

    test "accepts already-fetched body param maps without reading the adapter" do
      conn = conn(:post, "/") |> Map.put(:body_params, %{"count" => 10})

      assert {:ok, %{"count" => 10}, ^conn} = Signals.fetch(conn)
      assert Signals.read(conn) == %{"count" => 10}
    end

    test "rejects Plug.Parsers' _json wrapper for a non-object document" do
      for value <- [[], "value", 42, true, nil] do
        conn = conn(:post, "/") |> Map.put(:body_params, %{"_json" => value})
        assert {:error, :not_an_object, ^conn} = Signals.fetch(conn)
      end
    end

    test "accepts an already-fetched object that has _json plus real signal keys" do
      body_params = %{"_json" => "metadata", "count" => 1}
      conn = conn(:post, "/") |> Map.put(:body_params, body_params)

      assert {:ok, ^body_params, ^conn} = Signals.fetch(conn)
      assert Signals.read(conn) == body_params
    end

    test "rejects a non-object body after RenameCsrfParam added _csrf_token (audit A5)" do
      for json <- ["[]", "42", "null"] do
        conn =
          conn(:post, "/", json)
          |> Plug.Conn.put_req_header("content-type", "application/json")
          |> Plug.Parsers.call(Plug.Parsers.init(parsers: [:json], json_decoder: Jason))
          |> Map.update!(:query_params, fn _ -> %{"datastar" => ~s({"csrf":"tok"})} end)
          |> Dstar.Plugs.RenameCsrfParam.call(Dstar.Plugs.RenameCsrfParam.init([]))

        assert conn.body_params["_csrf_token"] == "tok"
        assert {:error, :not_an_object, _conn} = Signals.fetch(conn)
        assert_raise ArgumentError, fn -> Signals.read(conn) end
      end
    end

    test "DELETE reads the body when there is no datastar query param" do
      conn =
        conn(:delete, "/", ~s({"id":7}))
        |> Plug.Conn.put_req_header("content-type", "application/json")

      assert {:ok, %{"id" => 7}, _conn} = Signals.fetch(conn)

      parsed = Plug.Parsers.call(conn, Plug.Parsers.init(parsers: [:json], json_decoder: Jason))
      assert Signals.read(parsed) == %{"id" => 7}
    end

    test "DELETE prefers the datastar query param over the body" do
      conn =
        conn(
          :delete,
          "/?datastar=" <> URI.encode_www_form(~s({"from":"query"})),
          ~s({"from":"body"})
        )
        |> Plug.Conn.put_req_header("content-type", "application/json")

      assert {:ok, %{"from" => "query"}, _conn} = Signals.fetch(conn)
    end

    test "rejects arrays, scalars, and null from either transport" do
      for json <- ["[]", ~s("value"), "42", "true", "null"] do
        query_conn = conn(:get, "/?datastar=" <> URI.encode_www_form(json))
        body_conn = conn(:post, "/", json)

        assert {:error, :not_an_object, _conn} = Signals.fetch(query_conn)
        assert {:error, :not_an_object, _conn} = Signals.fetch(body_conn)
      end
    end

    test "reports malformed JSON instead of treating it as empty signals" do
      assert {:error, :malformed, _conn} = Signals.fetch(conn(:post, "/", "{"))

      for json <- ["{", ""] do
        query_conn = conn(:delete, "/?datastar=" <> URI.encode_www_form(json))
        assert {:error, :malformed, _conn} = Signals.fetch(query_conn)
      end
    end

    test "accepts a payload exactly at max_bytes on both transports" do
      json = ~s({"a":1})
      assert byte_size(json) == 7

      assert {:ok, %{"a" => 1}, _conn} = Signals.fetch(conn(:post, "/", json), max_bytes: 7)

      query_conn = conn(:get, "/?datastar=" <> URI.encode_www_form(json))
      assert {:ok, %{"a" => 1}, _conn} = Signals.fetch(query_conn, max_bytes: 7)
    end

    test "rejects raw bodies over max_bytes and returns the updated conn" do
      conn = conn(:post, "/", ~s({"value":"too long"}))

      assert {:error, :too_large, updated_conn} = Signals.fetch(conn, max_bytes: 8)
      assert updated_conn != conn
      assert {:ok, _remaining, drained_conn} = Plug.Conn.read_body(updated_conn)
      assert drained_conn != updated_conn
    end

    test "rejects GET/DELETE payloads over the same max_bytes before decoding" do
      json = ~s({"value":"too long"})

      for method <- [:get, :delete] do
        conn = conn(method, "/?datastar=" <> URI.encode_www_form(json))
        assert {:error, :too_large, _conn} = Signals.fetch(conn, max_bytes: 8)
      end
    end

    test "bounds both adapter read options at max_bytes" do
      test_pid = self()

      defmodule OptionsAdapter do
        def read_req_body({test_pid, body}, opts) do
          send(test_pid, {:read_opts, opts})
          {:ok, body, {test_pid, ""}}
        end
      end

      conn = %{conn(:post, "/") | adapter: {OptionsAdapter, {test_pid, ~s({"ok":true})}}}

      assert {:ok, %{"ok" => true}, _conn} = Signals.fetch(conn, max_bytes: 1234)
      assert_receive {:read_opts, opts}
      assert opts[:length] == 1234
      assert opts[:read_length] == 1234
    end

    test "threads the conn through partial reads and accumulates within the limit" do
      state = {self(), [{:more, ~s({"count)}, {:ok, ~s(":1})}], 0}
      conn = %{conn(:post, "/") | adapter: {SequencedAdapter, state}}

      assert {:ok, %{"count" => 1}, fetched_conn} = Signals.fetch(conn, max_bytes: 20)
      assert {SequencedAdapter, {_test_pid, [], 2}} = fetched_conn.adapter
      assert_receive {:sequenced_read, 0, first_opts}
      assert_receive {:sequenced_read, 1, second_opts}
      assert first_opts[:length] == 20
      assert second_opts[:length] == 13
    end

    test "an adapter error after a partial read returns the latest conn" do
      state = {self(), [{:more, "{"}, {:error, :closed}], 0}
      conn = %{conn(:post, "/") | adapter: {SequencedAdapter, state}}

      assert {:error, {:read_body, :closed}, updated_conn} = Signals.fetch(conn, max_bytes: 20)
      assert {SequencedAdapter, {_test_pid, [{:error, :closed}], 1}} = updated_conn.adapter
    end

    test "returns first-call adapter errors with the original conn" do
      defmodule ErrorAdapter do
        def read_req_body(:state, _opts), do: {:error, :closed}
      end

      conn = %{conn(:post, "/") | adapter: {ErrorAdapter, :state}}

      assert {:error, {:read_body, :closed}, ^conn} = Signals.fetch(conn)
    end

    test "read/1 rejects unfetched raw bodies because it cannot return the updated conn" do
      assert_raise ArgumentError, ~r/Signals.fetch\/2/, fn ->
        Signals.read(conn(:post, "/", ~s({"count":1})))
      end
    end
  end

  describe "patch_raw/3" do
    test "multi-line JSON repeats the signals key so the client reassembles it" do
      conn = chunked_conn() |> Signals.patch_raw("{\n  \"a\": 1\n}")

      assert conn.resp_body ==
               "event: datastar-patch-signals\n" <>
                 "data: signals {\ndata: signals   \"a\": 1\ndata: signals }\n\n"
    end
  end

  describe "format_patch/2" do
    test "formats a basic signal patch" do
      result = Signals.format_patch(%{count: 42})

      assert result ==
               "event: datastar-patch-signals\ndata: signals {\"count\":42}\n\n"
    end

    test "honours event_id and retry like patch/3" do
      opts = [event_id: "e1", retry: 5000]
      conn = chunked_conn() |> Signals.patch(%{a: 1}, opts)

      assert conn.resp_body == Signals.format_patch(%{a: 1}, opts)
      assert conn.resp_body =~ "id: e1\nretry: 5000\n"
    end

    test "formats with only_if_missing" do
      result = Signals.format_patch(%{count: 0}, only_if_missing: true)
      assert result =~ "onlyIfMissing true"
      assert result =~ "signals {\"count\":0}"
    end
  end

  describe "remove_signals/3" do
    test "a single path is nulled and keeps the event id" do
      conn = Signals.remove_signals(chunked_conn(), "count", event_id: "remove-1")
      assert conn.resp_body =~ "id: remove-1\n"
      assert Dstar.Test.patched_signals(conn) == %{"count" => nil}
      Dstar.Test.assert_patched_signals(conn, %{count: nil})
    end

    test "nested removals preserve all paths with a shared prefix" do
      paths = ["user.profile.theme", "user.name", "user.email"]
      conn = Signals.remove_signals(chunked_conn(), paths)

      assert Dstar.Test.patched_signals(conn) == %{
               "user" => %{"name" => nil, "email" => nil, "profile" => %{"theme" => nil}}
             }
    end

    test "an ancestor path wins over its descendants in either order" do
      for paths <- [["user", "user.name"], ["user.name", "user"]] do
        conn = Signals.remove_signals(chunked_conn(), paths)

        assert Dstar.Test.patched_signals(conn) == %{"user" => nil}
        assert conn.resp_body == Signals.format_remove(paths)
      end
    end

    test "explains which part of the path is invalid" do
      for {path, message} <- [
            {"", "Signal path cannot be empty"},
            {".user", ~r/cannot start with a dot/},
            {"user.", ~r/cannot end with a dot/},
            {"user..profile", ~r/cannot contain consecutive dots/},
            {[:user], "Signal path must be a string, got: :user"},
            {["user", ~c"name"], ~r/must be a string/}
          ] do
        assert_raise ArgumentError, message, fn ->
          Signals.remove_signals(chunked_conn(), path)
        end
      end
    end
  end

  describe "format_remove/2" do
    test "formats removal of a single signal" do
      result = Signals.format_remove("count")

      assert result =~ "\"count\":null"
    end

    test "formats nested removals" do
      assert Dstar.Test.patched_signals(Signals.format_remove("user.profile")) ==
               %{"user" => %{"profile" => nil}}
    end

    test "overlapping paths give the same JSON in either order" do
      for {paths, expected} <- [
            # ancestor and descendant: the ancestor wins
            {["user", "user.name"], %{"user" => nil}},
            # an ancestor between two of its descendants
            {["user.profile.theme", "user", "user.email"], %{"user" => nil}},
            # duplicates
            {["user.name", "count", "user.name", "count"],
             %{"user" => %{"name" => nil}, "count" => nil}},
            # siblings
            {["user.name", "user.email", "count"],
             %{"user" => %{"name" => nil, "email" => nil}, "count" => nil}},
            # several levels of overlap next to untouched branches
            {["a.b.c.d", "a.b", "a.b.c", "a.x.y", "a.x", "a.keep.me", "z.q"],
             %{"a" => %{"b" => nil, "x" => nil, "keep" => %{"me" => nil}}, "z" => %{"q" => nil}}},
            # a shared string prefix is not an ancestor
            {["user", "username.first"], %{"user" => nil, "username" => %{"first" => nil}}}
          ] do
        forward = Signals.format_remove(paths)

        assert Dstar.Test.patched_signals(forward) == expected
        assert Signals.format_remove(Enum.reverse(paths)) == forward
      end
    end

    test "raises ArgumentError on a path that is not a string" do
      assert_raise ArgumentError, "Signal path must be a string, got: :user", fn ->
        Signals.format_remove([:user])
      end
    end

    test "formats with only_if_missing option" do
      result = Signals.format_remove("count", only_if_missing: true)

      assert result =~ "onlyIfMissing true"
      assert result =~ "\"count\":null"
    end

    test "raises on invalid path" do
      assert_raise ArgumentError, "Signal path cannot be empty", fn ->
        Signals.format_remove("")
      end
    end
  end

  describe "nudge/3" do
    test "patches an integer under nudges.<key>" do
      conn = Signals.nudge(chunked_conn(), "posts")

      assert %{"nudges" => %{"posts" => value}} = Dstar.Test.patched_signals(conn)
      assert is_integer(value)
    end

    test "sends a different value on every call" do
      # The client only fires data-on-signal-patch when a value actually
      # changes, so two nudges patching the same number would be one nudge.
      conn = chunked_conn() |> Signals.nudge("posts") |> Signals.nudge("posts")

      values =
        conn
        |> Dstar.Test.sse_events()
        |> Enum.flat_map(& &1.data)
        |> Enum.map(fn "signals " <> json -> get_in(Jason.decode!(json), ["nudges", "posts"]) end)

      assert [first, second] = values
      assert first != second
    end

    test "accepts an atom key" do
      conn = Signals.nudge(chunked_conn(), :posts)

      assert %{"nudges" => %{"posts" => _}} = Dstar.Test.patched_signals(conn)
    end

    test "passes options through to patch/3" do
      conn = Signals.nudge(chunked_conn(), "posts", event_id: "e1")

      assert conn.resp_body =~ "id: e1\n"
    end

    test "raises when the key is not a bare signal path segment" do
      for bad <- ["", "posts.recent", "posts-recent", "a b", "$posts"] do
        assert_raise ArgumentError, ~r/nudge key/, fn ->
          Signals.nudge(chunked_conn(), bad)
        end
      end
    end
  end
end
