defmodule Dstar.ElementsTest do
  use ExUnit.Case, async: true
  import Plug.Test

  alias Dstar.{Elements, SSE}

  # Helper to create a chunked SSE conn
  defp chunked_conn do
    conn(:post, "/test")
    |> SSE.start()
  end

  # An SSE frame ends with exactly one blank line (the "\n\n" terminator).
  # A blank line anywhere *before* that boundary would dispatch a forged
  # event, so its presence means a value broke out of its `data:` field.
  # The browser's EventSource splits on CR, LF, or CRLF (WHATWG spec), so
  # we split the same way.
  defp internal_blank_line?(frame) do
    frame
    |> String.replace_suffix("\n\n", "")
    |> String.split(["\r\n", "\r", "\n"])
    |> Enum.any?(&(&1 == ""))
  end

  test "patch/3 sends the formatted frame including event_id and retry" do
    opts = [selector: "#a", mode: :inner, event_id: "e1", retry: 5000]
    conn = Elements.patch(chunked_conn(), "<p>\nx</p>", opts)
    assert conn.resp_body == Elements.format_patch("<p>\nx</p>", opts)
    assert conn.resp_body =~ "id: e1\nretry: 5000\n"
  end

  describe "format_patch/2" do
    test "formats a basic element patch with selector" do
      result = Elements.format_patch("<span>42</span>", selector: "#count")

      assert result ==
               "event: datastar-patch-elements\n" <>
                 "data: selector #count\n" <>
                 "data: elements <span>42</span>\n\n"
    end

    test "formats element patch without selector (ID-based targeting)" do
      result = Elements.format_patch("<div id=\"feed\">New content</div>")

      assert result ==
               "event: datastar-patch-elements\n" <>
                 "data: elements <div id=\"feed\">New content</div>\n\n"
    end

    test "explicit outer mode and HTML namespace are omitted, just like the defaults" do
      assert Elements.format_patch("<div/>", mode: :outer, namespace: :html) ==
               Elements.format_patch("<div/>")
    end

    test "emits the selector and requested insertion mode" do
      for mode <- [:inner, :replace, :prepend, :append, :before, :after] do
        result = Elements.format_patch("<li/>", selector: "#items", mode: mode)
        assert result =~ "data: selector #items\ndata: mode #{mode}\n"
      end
    end

    test "formats with view transitions" do
      result =
        Elements.format_patch("<div>smooth</div>",
          selector: "#box",
          use_view_transitions: true
        )

      assert result =~ "useViewTransition true"
    end

    test "formats multiline HTML" do
      html = "<div>\n  <span>hello</span>\n</div>"
      result = Elements.format_patch(html, selector: "#target")
      assert result =~ "elements <div>"
      assert result =~ "elements   <span>hello</span>"
      assert result =~ "elements </div>"
    end

    test "emits non-HTML namespaces" do
      for {namespace, html} <- [svg: "<circle/>", mathml: "<math><mi>x</mi></math>"] do
        result = Elements.format_patch(html, selector: "#target", namespace: namespace)
        assert result =~ "data: namespace #{namespace}\n"
      end
    end

    test "raises on invalid namespace" do
      assert_raise ArgumentError, ~r/Invalid namespace/, fn ->
        Elements.format_patch("<element/>", selector: "#x", namespace: :xml)
      end
    end

    # patch/3 has always rejected this; format_patch/2 used to accept it and
    # emit `mode bogus` on the wire, because the two built their data lines
    # from separate inlined copies of the same logic.
    test "raises on invalid mode, like patch/3" do
      assert_raise ArgumentError, ~r/Invalid patch mode/, fn ->
        Elements.format_patch("<div id=\"a\">x</div>", mode: :bogus)
      end
    end

    test "raises when html is nil and mode is not :remove" do
      assert_raise ArgumentError, ~r/elements content is required/, fn ->
        Elements.format_patch(nil, selector: "#x", mode: :inner)
      end
    end

    test "allows nil html when mode is :remove" do
      result = Elements.format_patch(nil, selector: "#old", mode: :remove)
      assert result =~ "mode remove"
      assert result =~ "selector #old"
      refute result =~ "data: elements"
    end
  end

  describe "SSE frame injection via carriage returns (S1)" do
    test "a lone CR in element HTML cannot forge a second SSE event" do
      # Attacker-controlled content (e.g. a display name) carrying CRs that,
      # if passed through verbatim, would dispatch a forged patch-signals
      # event setting isAdmin=true on every viewer's client.
      name = "Bob\r\revent: datastar-patch-signals\rdata: signals {\"isAdmin\":true}\r\r"
      html = "<div id=\"card\">#{name}</div>"

      frame = Elements.format_patch(html, selector: "#card")

      # No raw CR may survive into the wire frame — it is a line terminator.
      refute frame =~ "\r"
      # No premature blank line, so the stream dispatches exactly one event.
      refute internal_blank_line?(frame)
      # The injected "event:" text must be neutralized into a data payload,
      # never a standalone SSE field.
      refute frame =~ "\ndata: signals {\"isAdmin\":true}"
    end

    test "a CR in the selector cannot forge a second SSE event" do
      frame =
        Elements.format_patch("<div>x</div>", selector: "#a\r\revent: datastar-patch-signals")

      refute frame =~ "\r"
      refute internal_blank_line?(frame)
    end

    test "a line break in the selector cannot inject extra fields into the event" do
      # The client folds a `data: <key> <value>` line into the event's field
      # map and *accumulates* repeats, so an injected `elements` line is
      # prepended to the real HTML and morphed into the DOM — stored XSS from
      # nothing worse than a selector built out of untrusted data.
      for break_char <- ["\n", "\r", "\r\n"] do
        frame =
          Elements.format_patch("<li id=\"row-1\">legit</li>",
            selector: "#row-1#{break_char}elements <img src=x onerror=alert(1)>"
          )

        # The payload survives as inert text inside the selector value (where
        # it simply matches nothing); what must not happen is a second field.
        assert length(String.split(frame, "data: elements ")) == 2,
               "injected a second elements field with #{inspect(break_char)}: #{inspect(frame)}"

        assert length(String.split(frame, "\ndata: ")) == 3,
               "injected an extra field with #{inspect(break_char)}: #{inspect(frame)}"
      end
    end

    test "a line break in the view transition selector cannot inject extra fields" do
      for break_char <- ["\n", "\r", "\r\n"] do
        frame =
          Elements.format_patch("<li id=\"row-1\">legit</li>",
            use_view_transitions: true,
            view_transition_selector: "#main#{break_char}elements <img src=x onerror=alert(1)>"
          )

        assert frame ==
                 "event: datastar-patch-elements\ndata: useViewTransition true\n" <>
                   "data: viewTransitionSelector #mainelements <img src=x onerror=alert(1)>\n" <>
                   "data: elements <li id=\"row-1\">legit</li>\n\n"
      end
    end

    test "a line break in the selector cannot inject a mode field" do
      frame =
        Elements.format_patch("<div id=\"a\">x</div>", selector: "#a\nmode remove")

      refute frame =~ "data: mode"
    end

    test "remove/3 does not let a line break redirect the selector" do
      # A string primary key in a DOM id is the realistic source here.
      frame = Elements.format_remove("#post-evil\nselector body > *")

      assert length(String.split(frame, "data: selector ")) == 2
      assert length(String.split(frame, "\ndata: ")) == 3
    end

    test "CRLF multiline HTML renders one clean elements line per physical line" do
      html = "<div>\r\n  <span>hi</span>\r\n</div>"

      frame = Elements.format_patch(html, selector: "#t")

      refute frame =~ "\r"
      assert frame =~ "data: elements <div>\n"
      assert frame =~ "data: elements   <span>hi</span>\n"
      assert frame =~ "data: elements </div>\n"
    end

    test "lone-CR multiline HTML splits into separate elements lines" do
      html = "<p>one</p>\r<p>two</p>"

      frame = Elements.format_patch(html, selector: "#t")

      refute frame =~ "\r"
      assert frame =~ "data: elements <p>one</p>\n"
      assert frame =~ "data: elements <p>two</p>\n"
    end

    test "literal backslash-r text is not treated as a line break" do
      # The two characters "\\" and "r" (not a CR byte) must stay on one line.
      frame = Elements.format_patch("<p>a\\rb</p>", selector: "#t")

      assert frame =~ "data: elements <p>a\\rb</p>\n"
    end
  end

  describe "format_remove/2" do
    test "formats a basic element removal" do
      result = Elements.format_remove("#target")
      assert Elements.remove(chunked_conn(), "#target").resp_body == result

      assert result ==
               "event: datastar-patch-elements\n" <>
                 "data: selector #target\n" <>
                 "data: mode remove\n\n"
    end

    test "formats removal with multiple selectors" do
      result = Elements.format_remove("#feed, #other")
      assert result =~ "mode remove"
      assert result =~ "selector #feed, #other"
      refute result =~ "data: elements"
    end

    test "passes view transitions and event metadata through" do
      opts = [use_view_transitions: true, event_id: "rm-1", retry: 2000]

      assert Elements.format_remove("#old", opts) ==
               "event: datastar-patch-elements\nid: rm-1\nretry: 2000\n" <>
                 "data: selector #old\ndata: mode remove\ndata: useViewTransition true\n\n"
    end
  end

  # These helpers used to merge their fixed selector and mode under the
  # caller's options, so `remove(conn, "#old", selector: "body")` removed the
  # body and `append(..., mode: :remove)` did not append.
  describe "reserved options on the single-purpose helpers" do
    @html ~s(<li id="post-1">hi</li>)

    defp reserved_calls(opts) do
      [
        {"remove/3", fn -> Elements.remove(chunked_conn(), "#old", opts) end},
        {"format_remove/2", fn -> Elements.format_remove("#old", opts) end},
        {"append/4", fn -> Elements.append(chunked_conn(), @html, "#posts", opts) end},
        {"upsert/3", fn -> Elements.upsert(chunked_conn(), @html, opts) end}
      ]
    end

    test "raise for :selector and for :mode, naming the helper and patch/3" do
      for {reserved, opts} <- [
            {":selector", [selector: "body"]},
            {":mode", [mode: :inner]},
            {":selector and :mode", [event_id: "e1", selector: "body", mode: :remove]}
          ],
          {name, call} <- reserved_calls(opts) do
        error = assert_raise ArgumentError, call

        assert error.message =~ "Dstar.Elements.#{name} does not accept #{reserved}:"
        assert error.message =~ "Dstar.Elements.patch/3"
      end
    end

    test "raise even when the value matches what the helper sends" do
      assert_raise ArgumentError, fn -> Elements.format_remove("#old", mode: :remove) end

      assert_raise ArgumentError, fn ->
        Elements.append(chunked_conn(), @html, "#posts", mode: :append)
      end

      assert_raise ArgumentError, fn -> Elements.upsert(chunked_conn(), @html, mode: :outer) end
    end

    test "keep that message when another option is unknown too" do
      for {name, call} <- reserved_calls(selectr: "#a", mode: :inner) do
        error = assert_raise ArgumentError, call
        assert error.message =~ "Dstar.Elements.#{name} does not accept :mode: it always"
      end
    end
  end

  # As in the Go and Clojure SDKs, a removal takes the options of a patch.
  test "remove/3 and format_remove/2 accept :namespace and send it" do
    event =
      "event: datastar-patch-elements\ndata: selector #old\ndata: mode remove\ndata: namespace svg\n\n"

    assert Elements.format_remove("#old", namespace: :svg) == event
    assert Elements.remove(chunked_conn(), "#old", namespace: :svg).resp_body == event
  end

  # The specification sends viewTransitionSelector only with useViewTransition,
  # and the Go and Clojure SDKs write it straight after that line.
  describe ":view_transition_selector" do
    @row ~s(<li id="post-1">hi</li>)
    @elements "data: elements <li id=\"post-1\">hi</li>\n"

    # {function, call, the data lines before the view transition lines, and after}
    defp transition_calls do
      [
        {"patch/3",
         &Elements.patch(chunked_conn(), @row, [selector: "#posts", namespace: :svg] ++ &1).resp_body,
         "data: selector #posts\ndata: namespace svg\n", @elements},
        {"format_patch/2",
         &Elements.format_patch(@row, [selector: "#posts", namespace: :svg] ++ &1),
         "data: selector #posts\ndata: namespace svg\n", @elements},
        {"append/4", &Elements.append(chunked_conn(), @row, "#posts", &1).resp_body,
         "data: selector #posts\ndata: mode append\n", @elements},
        {"upsert/3", &Elements.upsert(chunked_conn(), @row, &1).resp_body, "", @elements},
        {"remove/3", &Elements.remove(chunked_conn(), "#post-1", &1).resp_body,
         "data: selector #post-1\ndata: mode remove\n", ""},
        {"format_remove/2", &Elements.format_remove("#post-1", &1),
         "data: selector #post-1\ndata: mode remove\n", ""}
      ]
    end

    defp assert_transition_lines(opts, lines) do
      for {name, call, before, rest} <- transition_calls() do
        assert call.(opts) ==
                 "event: datastar-patch-elements\n" <> before <> lines <> rest <> "\n",
               "#{name} with #{inspect(opts)}"
      end
    end

    test "is sent after useViewTransition when view transitions are on" do
      assert_transition_lines(
        [use_view_transitions: true, view_transition_selector: "#main"],
        "data: useViewTransition true\ndata: viewTransitionSelector #main\n"
      )
    end

    test "is not sent when view transitions are off" do
      assert_transition_lines([view_transition_selector: "#main"], "")

      assert_transition_lines(
        [use_view_transitions: false, view_transition_selector: "#main"],
        ""
      )
    end

    test "is not sent when it is empty" do
      assert_transition_lines(
        [use_view_transitions: true, view_transition_selector: ""],
        "data: useViewTransition true\n"
      )
    end

    test "raises unless it is a string, with view transitions on or off" do
      for value <- [nil, :main, 1, ["#main"]],
          flag <- [[], [use_view_transitions: true]],
          {name, call, _before, _rest} <- transition_calls() do
        error =
          assert_raise ArgumentError, fn -> call.(flag ++ [view_transition_selector: value]) end

        assert error.message ==
                 "Invalid :view_transition_selector: #{inspect(value)}. Must be a string",
               name
      end
    end
  end

  describe "remove/3" do
    test "sends the selector and removal mode with event metadata" do
      conn = Elements.remove(chunked_conn(), ".temporary", event_id: "rm-1", retry: 2000)

      assert conn.resp_body ==
               "event: datastar-patch-elements\nid: rm-1\nretry: 2000\n" <>
                 "data: selector .temporary\ndata: mode remove\n\n"
    end
  end

  describe "patch/3" do
    test "targets by id when no selector is supplied" do
      html = ~s(<div id="feed">content</div>)
      conn = Elements.patch(chunked_conn(), html)
      assert conn.resp_body == Elements.format_patch(html)
    end

    test "removes without sending element content" do
      conn = Elements.patch(chunked_conn(), nil, selector: "#old", mode: :remove)
      assert conn.resp_body == Elements.format_remove("#old")
    end

    test "raises with nil html and non-remove mode" do
      conn = chunked_conn()

      assert_raise ArgumentError, ~r/elements content is required/, fn ->
        Elements.patch(conn, nil, selector: "#x", mode: :outer)
      end
    end
  end

  describe "append/4" do
    test "emits selector and append mode" do
      conn = Elements.append(chunked_conn(), "<li id=\"post-1\">hi</li>", "#posts")

      assert conn.resp_body ==
               "event: datastar-patch-elements\n" <>
                 "data: selector #posts\n" <>
                 "data: mode append\n" <>
                 "data: elements <li id=\"post-1\">hi</li>\n\n"
    end

    test "passes namespace, view transitions and event metadata through" do
      opts = [namespace: :svg, use_view_transitions: true, event_id: "e1", retry: 2000]
      conn = Elements.append(chunked_conn(), "<circle/>", "#chart", opts)

      assert conn.resp_body ==
               "event: datastar-patch-elements\nid: e1\nretry: 2000\n" <>
                 "data: selector #chart\ndata: mode append\ndata: namespace svg\n" <>
                 "data: useViewTransition true\ndata: elements <circle/>\n\n"
    end

    test "accepts a {:safe, iodata} tuple" do
      conn = Elements.append(chunked_conn(), {:safe, ["<li>", "hi", "</li>"]}, "#posts")

      assert conn.resp_body =~ "data: elements <li>hi</li>\n"
    end
  end

  describe "upsert/3" do
    test "emits no selector line so Datastar targets by element id" do
      conn = Elements.upsert(chunked_conn(), "<li id=\"post-1\">hi</li>")

      assert conn.resp_body ==
               "event: datastar-patch-elements\n" <>
                 "data: elements <li id=\"post-1\">hi</li>\n\n"
    end

    test "passes namespace, view transitions and event metadata through" do
      opts = [namespace: :svg, use_view_transitions: true, event_id: "e1", retry: 2000]
      conn = Elements.upsert(chunked_conn(), ~s(<circle id="dot"/>), opts)

      assert conn.resp_body ==
               "event: datastar-patch-elements\nid: e1\nretry: 2000\n" <>
                 "data: namespace svg\ndata: useViewTransition true\n" <>
                 "data: elements <circle id=\"dot\"/>\n\n"
    end
  end
end
