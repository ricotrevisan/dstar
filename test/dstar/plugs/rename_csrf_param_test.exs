defmodule Dstar.Plugs.RenameCsrfParamTest do
  use ExUnit.Case, async: true
  import Plug.Test

  alias Dstar.Plugs.RenameCsrfParam

  describe "init/1" do
    test "defaults and independent parameter overrides" do
      defaults = %{
        from: "csrf",
        datastar_param: "datastar",
        max_bytes: Dstar.Signals.default_max_bytes()
      }

      assert RenameCsrfParam.init([]) == defaults
      assert RenameCsrfParam.init(from: "my_token") == %{defaults | from: "my_token"}
      assert RenameCsrfParam.init(datastar_param: "ds") == %{defaults | datastar_param: "ds"}
    end

    test "raises on invalid :max_bytes" do
      for bad <- [nil, 0, -1, "64000"] do
        assert_raise ArgumentError, ~r/:max_bytes must be a positive integer/, fn ->
          RenameCsrfParam.init(max_bytes: bad)
        end
      end
    end
  end

  # Keep the two sources separate, as Plug.Parsers does, even when keys overlap.
  defp request(method, query, body) do
    %{
      conn(method, "/test")
      | query_params: query,
        body_params: body,
        params: Map.merge(query, body)
    }
  end

  defp rename(conn, opts \\ []), do: RenameCsrfParam.call(conn, RenameCsrfParam.init(opts))

  describe "parsed body" do
    test "adds only the token to body_params and leaves merged params unchanged" do
      for body <- [
            %{"csrf" => "abc123-XYZ_789+/="},
            %{"csrf" => "token-123", "other" => "value"},
            %{
              "csrf" => "form-token",
              "user" => %{"email" => "user@example.com", "password" => "pass"}
            }
          ] do
        conn = request(:post, %{}, body)
        assert rename(conn) == %{conn | body_params: Map.put(body, "_csrf_token", body["csrf"])}
      end
    end

    test "copies a custom source without removing it" do
      conn = request(:post, %{}, %{"my_token" => "custom"})

      assert rename(conn, from: "my_token").body_params == %{
               "my_token" => "custom",
               "_csrf_token" => "custom"
             }
    end

    test "missing, empty or non-string tokens leave the request untouched" do
      for body <- [%{}, %{"other" => "value"}, %{"datastar" => ~s({"csrf":"body-ds"})}] do
        conn = request(:post, %{}, body)
        assert rename(conn) == conn
      end

      for token <- [nil, "", ["x"], 123, %{"evil" => true}] do
        conn = request(:post, %{}, %{"csrf" => token})
        assert rename(conn) == conn
      end
    end

    test "passes through an unfetched body after Plug.Parsers skips text/plain" do
      parsers =
        Plug.Parsers.init(parsers: [:urlencoded, {:json, json_decoder: Jason}], pass: ["*/*"])

      conn =
        conn(:post, "/test", "hello=world")
        |> Plug.Conn.put_req_header("content-type", "text/plain")
        |> Plug.Parsers.call(parsers)

      assert %Plug.Conn.Unfetched{} = conn.body_params
      assert rename(conn) == conn
    end
  end

  describe "datastar query parameter" do
    test "leaves GET, HEAD and OPTIONS untouched" do
      for method <- [:get, :head, :options] do
        conn = request(method, %{"datastar" => ~s({"csrf":"token"}), "csrf" => "t"}, %{})
        assert rename(conn) == conn
      end
    end

    test "copies only the token on PATCH and DELETE" do
      for method <- [:patch, :delete] do
        conn = request(method, %{"datastar" => ~s({"csrf":"token","count":5})}, %{})
        assert rename(conn) == %{conn | body_params: %{"_csrf_token" => "token"}}
      end
    end

    test "fetches an encoded query when the parser left query_params unfetched" do
      query = URI.encode_query(%{"datastar" => ~s({"csrf":"a+b="})})
      conn = %{conn(:delete, "/test?" <> query) | body_params: %{}}
      assert %Plug.Conn.Unfetched{} = conn.query_params
      assert rename(conn).body_params == %{"_csrf_token" => "a+b="}
    end

    test "supports custom names and already-decoded maps" do
      conn = request(:delete, %{"datastar" => ~s({"my_token":"custom"})}, %{})
      assert rename(conn, from: "my_token").body_params == %{"_csrf_token" => "custom"}

      conn = request(:delete, %{"ds" => ~s({"csrf":"ds-token"})}, %{})
      assert rename(conn, datastar_param: "ds").body_params == %{"_csrf_token" => "ds-token"}

      conn = request(:delete, %{"datastar" => %{"csrf" => "map-token"}}, %{})
      assert rename(conn).body_params == %{"_csrf_token" => "map-token"}
    end

    test "ignores malformed JSON, missing keys and non-string tokens" do
      for value <- ["not-json{{", ~s({"count":5}), ~s({"csrf":["x"]})] do
        conn = request(:delete, %{"datastar" => value}, %{})
        assert rename(conn) == conn
      end
    end

    test "accepts a payload at the byte limit but skips it one byte over" do
      json = ~s({"csrf":"ds-token","pad":"é"})
      conn = request(:delete, %{"datastar" => json}, %{})

      assert rename(conn, max_bytes: byte_size(json)).body_params == %{
               "_csrf_token" => "ds-token"
             }

      assert rename(conn, max_bytes: byte_size(json) - 1) == conn
    end
  end

  describe "source precedence" do
    test "existing body _csrf_token wins over both body and query sources" do
      for {method, query, body} <- [
            {:post, %{}, %{"csrf" => "new"}},
            {:post, %{}, %{"setting" => "value"}},
            {:post, %{"datastar" => ~s({"csrf":"nested"})}, %{}},
            {:delete, %{"datastar" => ~s({"csrf":"nested"})}, %{}}
          ] do
        conn = request(method, query, Map.put(body, "_csrf_token", "existing"))
        assert rename(conn) == conn
      end
    end

    test "query _csrf_token neither supplies a token nor blocks valid sources" do
      query = %{"_csrf_token" => "query-only"}
      conn = request(:post, query, %{"other" => "value"})
      assert rename(conn) == conn

      conn = request(:post, query, %{"csrf" => "body"})
      assert rename(conn).body_params["_csrf_token"] == "body"

      conn = request(:delete, Map.put(query, "datastar", ~s({"csrf":"nested"})), %{})
      assert rename(conn).body_params == %{"_csrf_token" => "nested"}
    end

    test "a valid body source wins, but an invalid one falls through to datastar" do
      query = %{"datastar" => ~s({"csrf":"nested"})}

      assert rename(request(:post, query, %{"csrf" => "body"})).body_params["_csrf_token"] ==
               "body"

      assert rename(request(:post, query, %{"csrf" => ["x"]})).body_params["_csrf_token"] ==
               "nested"
    end

    test "a query-only source is the last fallback" do
      query = %{"csrf" => "query"}
      assert rename(request(:delete, query, %{})).body_params == %{"_csrf_token" => "query"}
      query = Map.put(query, "datastar", ~s({"csrf":"nested"}))
      assert rename(request(:delete, query, %{})).body_params == %{"_csrf_token" => "nested"}
    end

    test "the header is preserved and never used as a body source" do
      for body <- [%{"other" => "value"}, %{"csrf" => "body-token"}] do
        conn =
          request(:post, %{}, body) |> Plug.Conn.put_req_header("x-csrf-token", "header-token")

        result = rename(conn)
        assert Plug.Conn.get_req_header(result, "x-csrf-token") == ["header-token"]
        assert Map.fetch(result.body_params, "_csrf_token") == Map.fetch(body, "csrf")
      end
    end

    test "a valid body token stops before the datastar query is decoded" do
      # Malformed JSON would be skipped either way, so the decode is detected
      # by its cost. Reductions count the work this process does, however busy
      # the machine is: decoding this value takes hundreds of thousands,
      # taking the body token a few dozen.
      nested = String.duplicate("[", 200_000) <> String.duplicate("]", 200_000)

      conn =
        request(:post, %{"datastar" => nested}, %{"csrf" => "body-token"})

      {:reductions, before} = Process.info(self(), :reductions)
      result = rename(conn)
      {:reductions, after_call} = Process.info(self(), :reductions)

      assert result.body_params["_csrf_token"] == "body-token"
      assert after_call - before < 10_000
    end
  end
end
