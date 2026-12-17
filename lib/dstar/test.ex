defmodule Dstar.Test do
  @moduledoc """
  Assertions for Dstar SSE responses in `Plug.Test` / `Phoenix.ConnTest`
  tests. Chunked SSE bodies accumulate in `conn.resp_body` on the test
  adapter; these helpers parse them back into events.

      conn = post(conn, "/counter/_event/increment")
      assert_patched_signals(conn, %{count: 1})
      assert_patched_element(conn, "#history")

  Every helper also takes a raw SSE body string in place of the conn, for
  events built without one:

      %{count: 1}
      |> Dstar.Signals.format_patch()
      |> assert_patched_signals(%{count: 1})
  """

  import ExUnit.Assertions, only: [assert: 2]

  @doc """
  Parses the SSE events from a conn (or raw body string) into a list of
  `%{type: String.t() | nil, data: [String.t()]}`.
  This parser understands Dstar's own SSE output format ("event: " / "data: " with a trailing space, LF line endings) — it is not a general-purpose SSE parser.
  """
  @spec sse_events(Plug.Conn.t() | String.t()) :: [%{type: String.t() | nil, data: [String.t()]}]
  def sse_events(%Plug.Conn{} = conn), do: sse_events(conn.resp_body || "")

  def sse_events(body) when is_binary(body) do
    body
    |> String.split("\n\n", trim: true)
    |> Enum.map(&parse_event/1)
    |> Enum.reject(&is_nil/1)
  end

  defp parse_event(block) do
    lines = String.split(block, "\n", trim: true)

    type =
      Enum.find_value(lines, fn
        "event: " <> type -> type
        _ -> nil
      end)

    data = for "data: " <> data <- lines, do: data

    if type != nil or data != [], do: %{type: type, data: data}
  end

  defp deep_merge(m1, m2) when is_map(m1) and is_map(m2) do
    Map.merge(m1, m2, fn _key, v1, v2 -> deep_merge(v1, v2) end)
  end

  defp deep_merge(_v1, v2), do: v2

  @doc """
  Returns the merged map of all signals patched on the conn, or in a raw SSE
  body string.
  """
  @spec patched_signals(Plug.Conn.t() | String.t()) :: map()
  def patched_signals(conn) do
    conn
    |> sse_events()
    |> Enum.filter(&(&1.type == "datastar-patch-signals"))
    |> Enum.flat_map(& &1.data)
    |> Enum.reduce(%{}, fn
      "signals " <> json, acc -> deep_merge(acc, Jason.decode!(json))
      _line, acc -> acc
    end)
  end

  @doc """
  Asserts the given signals (a subset) were patched. Keys may be atoms
  or strings — this convenience applies to **top-level keys only**;
  nested JSON object keys must be strings, since values compare against
  the JSON-decoded patch as-is.

  An expected `nil` passes only when the emitted JSON explicitly contains
  the key with a null value (a `nil` patch, which removes the signal). If
  the signal was never patched, the assertion fails with a "signal was not
  patched" message instead of silently passing on a missing key.

  Takes a conn or a raw SSE body string, and returns it for piping.
  """
  @spec assert_patched_signals(source, map()) :: source
        when source: Plug.Conn.t() | String.t()
  def assert_patched_signals(conn, expected) when is_map(expected) do
    actual = patched_signals(conn)

    for {key, value} <- expected do
      key = to_string(key)

      case Map.fetch(actual, key) do
        :error ->
          assert false,
                 "expected signal #{inspect(key)} to be patched to #{inspect(value)}, " <>
                   "but the signal was not patched. All patched signals: #{inspect(actual)}"

        {:ok, actual_value} ->
          assert actual_value == value,
                 "expected signal #{inspect(key)} to be patched to #{inspect(value)}, " <>
                   "got #{inspect(actual_value)}. All patched signals: #{inspect(actual)}"
      end
    end

    conn
  end

  @doc """
  Asserts a `datastar-patch-elements` event targets `target` — either via
  an explicit `selector` line or via an `id` attribute in the patched HTML
  (pass the target as `"#the-id"` in both cases).

  Takes a conn or a raw SSE body string, and returns it for piping.
  """
  @spec assert_patched_element(source, String.t()) :: source
        when source: Plug.Conn.t() | String.t()
  def assert_patched_element(conn, "#" <> _ = target) do
    events =
      conn
      |> sse_events()
      |> Enum.filter(&(&1.type == "datastar-patch-elements"))

    id = String.trim_leading(target, "#")

    found =
      Enum.any?(events, fn %{data: data} ->
        Enum.any?(data, fn
          "selector " <> selector -> selector == target
          "elements " <> html -> String.contains?(html, ~s(id="#{id}"))
          _other -> false
        end)
      end)

    assert found,
           "no datastar-patch-elements event targeting #{inspect(target)}. " <>
             "Element events: #{inspect(events)}"

    conn
  end

  def assert_patched_element(_conn, target) do
    raise ArgumentError,
          "assert_patched_element/2 only supports \"#id\" targets, got: #{inspect(target)}"
  end
end
