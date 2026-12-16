defmodule Dstar.ActionsTest do
  use ExUnit.Case, async: true

  alias Dstar.Actions

  doctest Dstar.Actions

  # Define test modules so String.to_existing_atom works in decode_module
  defmodule MyApp.CounterView do
  end

  defmodule MyApp.Web.ChatView do
  end

  describe "encode_module/1" do
    test "encodes a simple module" do
      assert Actions.encode_module(MyApp.CounterView) ==
               "dstar-actions_test-my_app-counter_view"
    end
  end

  describe "decode_module/1" do
    test "decodes an encoded module" do
      encoded = Actions.encode_module(MyApp.CounterView)
      assert Actions.decode_module(encoded) == {:ok, MyApp.CounterView}
    end

    test "roundtrips nested modules" do
      encoded = Actions.encode_module(MyApp.Web.ChatView)
      assert Actions.decode_module(encoded) == {:ok, MyApp.Web.ChatView}
    end

    test "returns error for nonexistent module" do
      assert Actions.decode_module("does_not-exist") == :error
    end
  end

  # ── Verb helpers ──────────────────────────────────────────────────────

  for verb <- ~w(post get put patch delete)a do
    test "#{verb} builds static, prefixed, literal and dynamic routes" do
      verb = unquote(verb)
      route = "/ds/dstar-actions_test-my_app-counter_view/save"
      assert apply(Dstar, verb, [MyApp.CounterView, "save"]) == ~s|@#{verb}("#{route}")|

      assert apply(Dstar, verb, [MyApp.CounterView, "save", [prefix: "/ws"]]) ==
               ~s|@#{verb}("/ws#{route}")|

      assert apply(Dstar, verb, ["save", [module: "my_module"]]) ==
               ~s|@#{verb}("/ds/my_module/save")|

      dynamic = apply(Dstar, verb, ["save"])
      assert String.starts_with?(dynamic, ~s|@#{verb}("/ds" + "/" + ((segment) =>|)
      assert dynamic =~ "invalid Dstar module segment"
      assert dynamic =~ "encodeURIComponent(segment)"
      assert String.ends_with?(dynamic, ~S|($_dstar_module) + "/save")|)
      assert dynamic == apply(Actions, verb, ["save"])
      assert dynamic == apply(Dstar, verb, ["save", [module: "$_dstar_module"]])
    end

    test "#{verb} raises on an option it does not accept" do
      verb = unquote(verb)

      for mod <- [Dstar, Actions] do
        assert_raise ArgumentError,
                     "Dstar.Actions.#{verb}/3 does not accept :prefx. Accepted options: :prefix.",
                     fn -> apply(mod, verb, [MyApp.CounterView, "save", [prefx: "/admin"]]) end

        assert_raise ArgumentError,
                     "Dstar.Actions.#{verb}/2 does not accept :modul. Accepted options: :module.",
                     fn -> apply(mod, verb, ["save", [modul: "my_module"]]) end
      end
    end
  end

  describe "unknown options" do
    test "each form rejects the other form's option" do
      assert_raise ArgumentError,
                   ~r|post/3 does not accept :module\. Accepted options: :prefix|,
                   fn ->
                     Actions.post(MyApp.CounterView, "save", module: "my_module")
                   end

      assert_raise ArgumentError,
                   ~r|post/2 does not accept :prefix\. Accepted options: :module|,
                   fn ->
                     Actions.post("save", prefix: "/admin")
                   end
    end

    test "names every unknown key once, next to a valid one" do
      assert_raise ArgumentError, ~r/does not accept :indicator, :headers\. Accepted/, fn ->
        Actions.post(MyApp.CounterView, "save",
          prefix: "/ws",
          indicator: "saving",
          headers: %{},
          indicator: "again"
        )
      end
    end

    test "rejects options that are not a keyword list" do
      assert_raise ArgumentError, ~r|post/2 expects its options as a keyword list|, fn ->
        Actions.post("save", [:module])
      end
    end
  end

  describe "action URL safety" do
    test "serializes caller-provided text instead of interpolating it into the expression" do
      payload = "x');alert(document.domain);//"
      prefix = "');alert(1);//"
      module = "x');alert(1);//"

      assert Actions.post(String, payload) ==
               ~S|@post("/ds/string/x%27%29%3Balert%28document%2Edomain%29%3B%2F%2F")|

      assert_raise ArgumentError, ~r/prefix/, fn ->
        Actions.post(String, "save", prefix: prefix)
      end

      assert Actions.post("save", module: module) ==
               ~S|@post("/ds/x%27%29%3Balert%281%29%3B%2F%2F/save")|
    end

    test "encodes every event and literal module value as one route segment" do
      values = [
        {"/", "%2F"},
        {"\\", "%5C"},
        {"a..b", "a%2E%2Eb"},
        {"?", "%3F"},
        {"#", "%23"},
        {"%2f", "%252f"},
        {"\r\n", "%0D%0A"},
        {"'\"", "%27%22"},
        {"café/東京", "caf%C3%A9%2F%E6%9D%B1%E4%BA%AC"}
      ]

      for {value, encoded} <- values do
        assert Actions.post(String, value) == ~s|@post("/ds/string/#{encoded}")|
        assert Actions.post("save", module: value) == ~s|@post("/ds/#{encoded}/save")|
      end
    end

    test "accepts only local absolute path prefixes" do
      for prefix <- [
            "//evil.test",
            "https://evil.test",
            "relative",
            "/x?y",
            "/x#y",
            "/\\evil",
            "/x\ny",
            "/%2F%2Fevil.test",
            "/x%3Fy",
            "/x%23y",
            "/x%0Ay",
            "/%5Cevil.test",
            "/bad%",
            "/%ZZ",
            "/%FF",
            "/a/../admin",
            "/a/%2E%2E/admin",
            "/./admin"
          ] do
        assert_raise ArgumentError, ~r/:prefix must be a local absolute path/, fn ->
          Actions.post(String, "save", prefix: prefix)
        end
      end

      assert Actions.post(String, "save", prefix: "/workspace/") ==
               ~S|@post("/workspace/ds/string/save")|

      assert Actions.post(String, "save", prefix: "/") == Actions.post(String, "save")
      assert Actions.post(String, "save", prefix: "") == Actions.post(String, "save")

      assert Actions.post(String, "save", prefix: "/caf%C3%A9") ==
               ~S|@post("/caf%C3%A9/ds/string/save")|
    end

    test "encodes unusual module atoms through the same segment rules" do
      assert Actions.post(:"Elixir.X/Y", "go") == ~S|@post("/ds/x%2F_y/go")|
    end

    test "rejects values that browser URL parsing would treat as missing or dot segments" do
      for value <- ["", ".", ".."] do
        assert_raise ArgumentError, ~r/path segment/, fn -> Actions.post(String, value) end

        assert_raise ArgumentError, ~r/path segment/, fn ->
          Actions.post("save", module: value)
        end
      end
    end
  end

  describe "js_value/1" do
    test "a quote in the value cannot end the literal" do
      hostile = "x'+alert(document.domain)+'\"</script><!--$evil"
      encoded = Actions.js_value(hostile)

      # One string literal: every inner `"` is backslash-escaped.
      assert encoded =~ ~r/\A"(?:[^"\\]|\\.)*"\z/
      refute encoded =~ "<"
      refute encoded =~ "$"
      assert Jason.decode!(encoded) == hostile
    end

    test "round-trips non-string values" do
      for value <- [42, 1.5, true, nil, [1, "a$"], %{"k" => "v</"}] do
        assert value |> Actions.js_value() |> Jason.decode!() == value
      end
    end
  end

  describe "on_nudge/2" do
    test "returns the Datastar attribute pair for a filtered signal-patch listener" do
      # Attribute names verified against the Datastar v1 bundle: the plugin is
      # registered as "on-signal-patch" and the filter is a sibling attribute.
      assert Actions.on_nudge("posts", "@post('/reload')") == %{
               "data-on-signal-patch" => "@post('/reload')",
               "data-on-signal-patch-filter" => ~S({"include":"^nudges\\.posts$"})
             }
    end

    test "emits a JSON filter so it needs no eval under a strict CSP" do
      %{"data-on-signal-patch-filter" => filter} = Actions.on_nudge("posts", "@post('/x')")

      assert Jason.decode!(filter) == %{"include" => "^nudges\\.posts$"}
    end

    test "accepts an atom key" do
      assert Actions.on_nudge(:posts, "@post('/x')") == Actions.on_nudge("posts", "@post('/x')")
    end

    test "raises when the key is not a bare signal path segment" do
      for bad <- ["", "posts.recent", "posts-recent", "a b", "$posts"] do
        assert_raise ArgumentError, ~r/nudge key/, fn ->
          Actions.on_nudge(bad, "@post('/x')")
        end
      end
    end
  end
end
