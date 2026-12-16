defmodule Dstar.ScriptsTest do
  use ExUnit.Case, async: true
  import Plug.Test

  alias Dstar.{Scripts, SSE}

  # Helper to create a chunked SSE conn
  defp chunked_conn do
    conn(:post, "/test")
    |> SSE.start()
  end

  # Inspecting the original, immutable conn cannot tell us whether a chunk was sent.
  defmodule NoWrites do
    def chunk(_, _), do: raise("unexpected SSE write before redirect rejection")
  end

  describe "execute/3" do
    test "passes event_id and retry through to the frame" do
      conn = chunked_conn() |> Scripts.execute("x()", event_id: "s1", retry: 5000)
      assert conn.resp_body =~ "id: s1\nretry: 5000\n"
    end

    test "empty attributes leave the default self-removing script intact" do
      conn = Scripts.execute(chunked_conn(), "alert('hi')")

      assert Scripts.execute(chunked_conn(), "alert('hi')", attributes: %{}).resp_body ==
               conn.resp_body

      assert conn.state == :chunked
      assert conn.resp_body =~ ~s[<script data-effect="el.remove()">alert('hi')</script>]
    end

    test "preserves custom attributes and escapes their values" do
      attrs = %{type: "module", async: "true", data_value: ~s(<script>"&"</script>)}
      conn = Scripts.execute(chunked_conn(), "test()", attributes: attrs)
      assert conn.resp_body =~ ~s[type="module"]
      assert conn.resp_body =~ ~s[async="true"]
      assert conn.resp_body =~ ~s[data_value="&lt;script&gt;&quot;&amp;&quot;&lt;/script&gt;"]
    end

    test "auto_remove adds data-effect alongside user attributes without wrapping the script" do
      conn =
        Scripts.execute(chunked_conn(), "test()",
          auto_remove: true,
          attributes: %{"type" => "module"}
        )

      assert conn.resp_body =~ ~s[data-effect="el.remove()"]
      assert conn.resp_body =~ ~s[type="module"]
      assert conn.resp_body =~ ">test()</script>"
      refute conn.resp_body =~ "document.currentScript.remove()"
      refute conn.resp_body =~ "(function(){"
    end

    test "auto_remove false leaves the script in place" do
      conn = Scripts.execute(chunked_conn(), "window.x = 1", auto_remove: false)
      assert conn.resp_body =~ "<script>window.x = 1</script>"
    end

    test "user can override data-effect via attributes" do
      conn = chunked_conn()

      result =
        Scripts.execute(conn, "test()",
          auto_remove: true,
          attributes: %{"data-effect" => "custom()"}
        )

      output = result.resp_body
      assert output =~ ~s[data-effect="custom()"]
      refute output =~ ~s[data-effect="el.remove()"]
    end
  end

  describe "script breakout escaping (S2)" do
    # Only the wrapper's closing tag should remain, regardless of case or terminator.
    defp script_closers(output), do: Regex.scan(~r{</script}i, output) |> length()

    test "neutralizes closing tags regardless of case, whitespace or trailing slash" do
      for payload <- [
            "</SCRIPT><img src=x onerror=alert(1)>",
            "</script ><svg onload=alert(1)>",
            "</script/>",
            "</script\t>",
            "</script>"
          ] do
        conn = Scripts.execute(chunked_conn(), "x = '#{payload}'", auto_remove: false)
        assert script_closers(conn.resp_body) == 1, conn.resp_body
        assert conn.resp_body =~ "'</script>"
      end
    end

    test "a lone <script opener in the body cannot end the wrapper (only the wrapper opener remains parseable)" do
      conn = chunked_conn()
      result = Scripts.execute(conn, "x = '<script>foo()'", auto_remove: false)
      output = result.resp_body

      # No </script closer is reachable, so the wrapper still closes exactly once.
      assert script_closers(output) == 1, output
    end

    test "preserves a <script opener inside a developer regex literal (no semantic flip)" do
      conn = chunked_conn()
      result = Scripts.execute(conn, "var re = /<script/", auto_remove: false)
      output = result.resp_body

      # Inserting a backslash would turn /<script/ into /<\script/ (\\s = whitespace
      # class) — a silent meaning change. Raw JS must be passed through verbatim.
      assert output =~ "var re = /<script/"
    end

    test "preserves an <!-- token inside a developer unicode regex literal (no SyntaxError)" do
      conn = chunked_conn()
      result = Scripts.execute(conn, "var re = /<!--[\\s\\S]*?-->/u", auto_remove: false)
      output = result.resp_body

      # /<\\!--/u is an Invalid escape (SyntaxError) — must not be introduced.
      assert output =~ "var re = /<!--[\\s\\S]*?-->/u"
    end

    test "console_log neutralizes </SCRIPT> in a user message" do
      conn = chunked_conn()
      result = Scripts.console_log(conn, "</SCRIPT><img src=x onerror=alert(1)>")
      output = result.resp_body

      assert script_closers(output) == 1, output
    end

    test "redirect neutralizes </SCRIPT> in the URL" do
      conn = chunked_conn()
      result = Scripts.redirect(conn, "/x</SCRIPT><img src=x onerror=alert(1)>")
      output = result.resp_body

      assert script_closers(output) == 1, output
    end

    test "a <!--<script> double-escape chain cannot inject a parseable closer" do
      conn = chunked_conn()
      # Without a reachable </script the wrapper still closes exactly once; the
      # injected text is inert (at worst it makes the wrapper's own close fail,
      # turning the payload into a syntax error with nothing after it).
      result = Scripts.execute(conn, "x = '<!--<script>alert(1)'", auto_remove: false)
      output = result.resp_body

      assert script_closers(output) == 1, output
    end

    test "does not alter legitimate JS comparison operators" do
      conn = chunked_conn()
      result = Scripts.execute(conn, "if (a < b && c > d) { run() }", auto_remove: false)
      output = result.resp_body

      assert output =~ "if (a < b && c > d) { run() }"
    end
  end

  describe "script attribute name validation (S3)" do
    test "rejects tag delimiters, quotes, spaces and newlines in attribute names" do
      for name <- [
            "x></script><img src=q onerror=alert(1)",
            "a\" onload=\"alert(1)",
            "a onload=alert(1)",
            "type\nx></script><img src=x onerror=alert(1)>",
            "type\n"
          ] do
        assert_raise ArgumentError, ~r/attribute name/i, fn ->
          Scripts.execute(chunked_conn(), "x = 1", attributes: %{name => "z"})
        end
      end
    end

    test "allows ordinary attribute names (letters, digits, - _ : .)" do
      conn = chunked_conn()

      result =
        Scripts.execute(conn, "x = 1",
          auto_remove: false,
          attributes: %{"type" => "module", "data-on:click" => "y", :data_value => "v"}
        )

      output = result.resp_body
      assert result.state == :chunked
      assert output =~ ~s(type="module")
      assert output =~ ~s(data-on:click="y")
      assert output =~ ~s(data_value="v")
    end

    test "escapes a non-binary (charlist) attribute value so it cannot break out" do
      conn = chunked_conn()

      result =
        Scripts.execute(conn, "x = 1",
          auto_remove: false,
          attributes: %{"type" => ~c"\"></script><img src=x onerror=alert(1)>"}
        )

      output = result.resp_body
      assert script_closers(output) == 1, output
      refute output =~ "<img src=x onerror"
    end

    test "escapes a non-binary (atom) attribute value so it cannot break out" do
      conn = chunked_conn()

      result =
        Scripts.execute(conn, "x = 1",
          auto_remove: false,
          attributes: %{"data-x" => :"\"></script><b>pwn"}
        )

      output = result.resp_body
      assert script_closers(output) == 1, output
    end
  end

  describe "redirect/3" do
    test "redirects to a path-absolute local URL" do
      output = assert_redirects("/workspaces")

      assert output =~ "setTimeout(function(){window.location.href="
    end

    test "allows local paths, queries and fragments" do
      assert_redirects("/search?q=1#results")
      assert_redirects("?x=1")
      assert_redirects("#section")
      assert_redirects("?x=1#frag")
      assert_redirects("/path\\with\\backslashes")
    end

    test "allows same-origin absolute URLs with an implicit or explicit default port" do
      assert_redirects("http://www.example.com/path")
      assert_redirects("http://www.example.com:80/path")
    end

    test "JSON-encodes quotes, backslashes, and CR/LF in the emitted JS" do
      url = "/path?name=O'Reilly\\ok"
      output = assert_redirects(url)

      # JSON double-quotes the value, so `'` is fine raw; a lone backslash
      # or line break must not appear unescaped inside the assignment.
      refute output =~ "href='/path"
      assert output =~ ~S|O'Reilly\\ok|
      refute output =~ "/path\n"
      refute output =~ "/path\r"
    end

    test "JSON-encodes CR/LF in a local path so they cannot break the JS string" do
      assert_redirects("/path\nwith\nnewlines\r")
    end

    test "escapes U+2028 and U+2029 in the emitted JS string" do
      url = "/path" <> <<0x2028::utf8, 0x2029::utf8>> <> "more"
      output = assert_redirects(url)

      refute String.contains?(output, <<0x2028::utf8>>)
      refute String.contains?(output, <<0x2029::utf8>>)
      assert output =~ "\\u2028"
      assert output =~ "\\u2029"
    end

    test "passes execute/3 options through" do
      result = Scripts.redirect(chunked_conn(), "/path", event_id: "redirect-1")

      assert result.resp_body =~ "id: redirect-1"
    end

    test "rejects non-web schemes regardless of case" do
      assert_rejected("javascript:alert(document.domain)")
      assert_rejected("JavaScript:alert(1)")
      assert_rejected("data:text/html,x")
      assert_rejected("DATA:text/html,x")
      assert_rejected("vbscript:msgbox(1)")
    end

    test "rejects schemes hidden behind leading whitespace" do
      assert_rejected("  javascript:alert(1)")
      assert_rejected("  DATA:text/html,x")
    end

    test "rejects schemes hidden behind control and Unicode whitespace" do
      assert_rejected("\tjavascript:alert(1)")
      assert_rejected("java\tscript:alert(1)")
      assert_rejected("javascript\t:alert(1)")
      assert_rejected(<<0x00A0::utf8, "javascript:alert(1)">>)
      assert_rejected(<<0x2028::utf8, "javascript:alert(1)">>)
      assert_rejected(<<0xFEFF::utf8, "javascript:alert(1)">>)
    end

    test "rejects protocol-relative URLs" do
      assert_rejected("//evil.example")
      assert_rejected("//evil.example/phish")
    end

    test "rejects misleading userinfo/host forms" do
      assert_rejected("https://trusted.example@evil.example/")
      assert_rejected("https://trusted.example@evil.example/", external: true)
      assert_rejected("https://trusted.example@evil.example/", allow: ["trusted.example"])
    end

    test "rejects a different host, scheme or port by default" do
      assert_rejected("https://evil.example")
      assert_rejected("https://example.com/path")
      assert_rejected("http://other.example.com/path")
      assert_rejected("https://www.example.com/path")
      assert_rejected("http://www.example.com:4000/path")
    end

    test "rejects a slash-backslash path that browsers may treat as protocol-relative" do
      assert_rejected("/\\evil.example")
    end

    # WHATWG strips ASCII tab/LF/CR anywhere before parsing, so these
    # become `//evil.example` in the browser. Scheme-only checks on the
    # stripped form are not enough — the stripped parse must also fail
    # the protocol-relative / host check.
    test "rejects tab/LF/CR smuggled into a path-absolute URL that browsers treat as protocol-relative" do
      assert_rejected("/\n/evil.example")
      assert_rejected("/\t/evil.example")
      assert_rejected("/\r/evil.example")
      assert_rejected("/\x7F/evil.example")
      assert_rejected("/\n//evil.example")
    end

    test "a newline inside a local path that does not become protocol-relative is still allowed" do
      # "/\nevil" strips to "/evil" — same-origin path, not "//evil".
      assert_redirects("/path\nwith\nnewlines")
    end

    test "tab/LF/CR smuggling still cannot sneak past external: true" do
      assert_rejected("/\n/evil.example", external: true)
      assert_rejected("/\t/evil.example", allow: ["evil.example"])
    end

    test "rejects non-http(s) schemes" do
      assert_rejected("ftp://files.example/x")
      assert_rejected("file:///etc/passwd")
    end

    test "rejects invalid UTF-8 even on a local path" do
      assert_rejected(<<"/path", 255>>)
    end

    test "rejects relative paths that are not path-absolute" do
      assert_rejected("workspaces")
      assert_rejected("./foo")
    end

    test "allows off-origin http(s) with external: true" do
      assert_redirects("https://ok.example/docs", external: true)
      assert_redirects("http://ok.example/docs", external: true)
    end

    test "rejects malformed allowlists before writing a response" do
      conn = %{chunked_conn() | adapter: {NoWrites, nil}}

      for invalid <- ["ok.example", [""], [:invalid]] do
        assert_raise ArgumentError, ~r/:allow must be a list of host strings/, fn ->
          Scripts.redirect(conn, "/path", allow: invalid)
        end
      end
    end

    test "allows an allowlisted host and rejects a non-matching host" do
      assert_redirects("https://ok.example/docs", allow: ["ok.example"])
      assert_rejected("https://evil.example/docs", allow: ["ok.example"])
    end

    test "allow matches the parsed host exactly, not as a suffix" do
      assert_rejected("https://evil.ok.example/docs", allow: ["ok.example"])
    end

    test "allow is case-insensitive against the parsed host" do
      assert_redirects("HTTPS://OK.EXAMPLE/docs", allow: ["ok.example"])
    end

    test "external: true still rejects dangerous schemes and protocol-relative URLs" do
      assert_rejected("javascript:alert(1)", external: true)
      assert_rejected("//evil.example", external: true)
    end

    test "explains how to opt in to an external redirect" do
      exception = assert_rejected("https://evil.example")
      assert exception.message =~ "external: true"
    end
  end

  defp assert_redirects(url, opts \\ []) do
    result = Scripts.redirect(chunked_conn(), url, opts)
    output = result.resp_body
    encoded = encode_redirect_url(url)

    assert result.state == :chunked
    assert output =~ "window.location.href=#{encoded}"
    output
  end

  defp assert_rejected(url, opts \\ []) do
    conn = chunked_conn()

    assert_raise ArgumentError, ~r/unsafe redirect destination/, fn ->
      Scripts.redirect(%{conn | adapter: {NoWrites, nil}}, url, opts)
    end
  end

  defp encode_redirect_url(url) do
    url
    |> Jason.encode!()
    |> String.replace(<<0x2028::utf8>>, "\\u2028")
    |> String.replace(<<0x2029::utf8>>, "\\u2029")
  end

  describe "console_log/3" do
    test "logs a basic string message" do
      result = Scripts.console_log(chunked_conn(), "Debug message")

      assert result.resp_body =~ ~s|console.log("Debug message")|
    end

    for level <- ~w(log warn error info debug)a do
      test "logs with #{level} level" do
        result = Scripts.console_log(chunked_conn(), "Hi", level: unquote(level))

        assert result.resp_body =~ ~s|console.#{unquote(level)}("Hi")|
      end
    end

    # A mistyped level used to fall through to :log, hiding the typo. Note
    # that :warning — Elixir's own Logger spelling — is one such typo.
    test "raises on an invalid level" do
      for bad <- [:invalid, :warning, "warn", nil] do
        assert_raise ArgumentError, ~r/invalid level/, fn ->
          Scripts.console_log(chunked_conn(), "Message", level: bad)
        end
      end
    end

    # U+2028 and U+2029 end a line in JavaScript, like CR and LF. The old
    # single-quote escaper let them through raw.
    test "a hostile message stays one argument inside one script element" do
      hostile = "It's \"C:\\Users\\x\"\r\nLS\u2028PS\u2029</script><!--$x"

      for message <- [hostile, %{"k" => hostile}, [hostile, 1]] do
        body = Scripts.console_log(chunked_conn(), message).resp_body

        # The whole script is one SSE data line: the call, then the wrapper's
        # own closing tag.
        assert [_, payload] =
                 Regex.run(~r{^data: elements <script[^>]*>console\.log\((.*)\)</script>$}m, body)

        refute payload =~ ~r/[\r\n\x{2028}\x{2029}<]/u
        # Valid JSON that decodes back to the message, so every quote and
        # backslash inside it is escaped and nothing follows the value.
        assert Jason.decode!(payload) == message
      end
    end

    test "raises on a binary that is not valid UTF-8" do
      assert_raise Jason.EncodeError, fn ->
        Scripts.console_log(chunked_conn(), <<"a", 255>>)
      end
    end

    test "logs maps, lists and nested data as JSON values" do
      for value <- [
            %{user: "alice", id: 123},
            [1, 2, 3],
            %{user: %{name: "Bob", tags: ["admin", "user"]}, count: 42}
          ] do
        conn = Scripts.console_log(chunked_conn(), value)
        assert conn.resp_body =~ "console.log(#{Jason.encode!(value)})"
      end
    end

    test "passes options through to execute/3" do
      result = Scripts.console_log(chunked_conn(), "Test", level: :warn, event_id: "log-1")

      assert result.resp_body =~ "id: log-1"
      assert result.resp_body =~ ~s|console.warn("Test")|
    end
  end
end
