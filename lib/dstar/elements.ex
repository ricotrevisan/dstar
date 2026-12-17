defmodule Dstar.Elements do
  @moduledoc """
  Functions for patching and removing DOM elements via SSE.

      conn |> patch("<div>New content</div>", selector: "#target")
      conn |> patch("<p>Inner</p>", selector: "#target", mode: :inner)
      conn |> remove("#target")

  `patch/3` and `format_patch/2` are the general-purpose functions: you choose
  the `:selector` and the `:mode`. `remove/3`, `format_remove/2`, `append/4`
  and `upsert/3` each do the one operation in their name. They set the selector
  and mode themselves, and raise `ArgumentError` when given `:selector` or
  `:mode`.

  Every function raises `ArgumentError` on an option its docs do not list, so
  a misspelt key such as `selectr:` cannot quietly patch a different target.
  """

  alias Dstar.{Options, SSE}

  # Event type for element patches
  @event_type "datastar-patch-elements"

  # Valid patch modes
  @valid_modes ~w(outer inner remove replace prepend append before after)a
  @valid_namespaces ~w(html svg mathml)a

  # Options the single-purpose helpers set themselves. A caller who passes one
  # wants a different operation, which is patch/3.
  @reserved_opts [:selector, :mode]

  # The options each function accepts: the same keys as its @spec and its docs.
  @transition_opts [:use_view_transitions, :view_transition_selector]
  @patch_opts [:selector, :mode, :namespace] ++ @transition_opts ++ [:event_id, :retry]
  @insert_opts [:namespace] ++ @transition_opts ++ [:event_id, :retry]
  @remove_opts [:namespace] ++ @transition_opts ++ [:event_id, :retry]

  @doc false
  # For Dstar.Page.Helpers.patch/4, which takes the options of patch/3.
  def patch_opts, do: @patch_opts

  @doc """
  Patches DOM elements with new HTML content.

  When no `:selector` is provided, each top-level element in the HTML
  must have an `id` attribute so Datastar can target it by ID.

  The `html` argument may be `nil` when using `mode: :remove` (elements
  are not needed for removal).

  > #### Raw HTML vs. HEEx {: .warning}
  >
  > Binary strings are sent verbatim without HTML escaping. Pass HEEx output
  > (`~H` / `Phoenix.HTML.safe()`) whenever rendering untrusted or user-supplied
  > data.

  ## Options

  - `:selector` - CSS selector for target elements (optional — defaults to element ID)
  - `:mode` - Patch mode (default: :outer). Only non-default values are sent.
  - `:namespace` - Element namespace: `:html`, `:svg`, `:mathml` (default: :html)
  - `:use_view_transitions` - Enable View Transitions API (default: false)
  - `:view_transition_selector` - CSS selector for the element the view
    transition is scoped to. Sent only with `use_view_transitions: true`. See
    "Scoped view transitions" below.
  - `:event_id` - Event ID for client tracking
  - `:retry` - Retry duration in milliseconds

  Any other option raises `ArgumentError`.

  ## Scoped view transitions

  `use_view_transitions: true` runs the patch inside a view transition of the
  whole document. Add `:view_transition_selector` to scope the transition to
  one element, the first the selector matches:

      conn
      |> patch(html,
        selector: "#results",
        use_view_transitions: true,
        view_transition_selector: "#main"
      )

  - The selector is sent only with `use_view_transitions: true`, as the
    Datastar SDK specification says and the Go and Clojure SDKs do. Without
    it nothing is sent and nothing transitions. An empty string is not sent
    either.
  - It must be a string; anything else raises `ArgumentError`. Like
    `:selector`, it loses any line breaks, so it cannot add a line to the
    event.
  - It needs Datastar v1.0.2 or later in the browser. An older 1.x client
    ignores the selector and transitions the whole document.
  - When the selector matches nothing, the client transitions the whole
    document. In a browser without element-scoped view transitions, the patch
    is applied with no transition. Where the browser does support them, a
    selector that is not valid CSS makes the client throw, and the patch is
    not applied.

  ## Examples

      # Patch by element ID (no selector needed)
      conn |> patch("<div id=\\"feed\\">New content</div>")

      # Patch with explicit selector
      conn |> patch("<div>Content</div>", selector: "#target")

      # Update inner HTML only
      conn |> patch("<p>New text</p>", selector: ".content", mode: :inner)

      # Append to element
      conn |> patch("<li>Item</li>", selector: "ul", mode: :append)

      # Remove by selector (no HTML needed)
      conn |> patch(nil, selector: "#old", mode: :remove)

      # SVG namespace
      conn |> patch("<circle cx='50' cy='50' r='40'/>", selector: "#svg", namespace: :svg)

      # With view transitions
      conn |> patch("<div>Smooth</div>", selector: "#box", use_view_transitions: true)

  """
  @spec patch(Plug.Conn.t(), String.t() | Phoenix.HTML.safe() | Phoenix.HTML.Safe.t() | nil, [
          {:selector, String.t()}
          | {:mode, :outer | :inner | :remove | :replace | :prepend | :append | :before | :after}
          | {:namespace, :html | :svg | :mathml}
          | {:use_view_transitions, boolean()}
          | {:view_transition_selector, String.t()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def patch(conn, html, opts \\ []) do
    Options.reject_unknown!(opts, "Dstar.Elements.patch/3", @patch_opts)
    send_patch(conn, html, opts)
  end

  @doc """
  Removes elements from the DOM by selector.

  Sends a `datastar-patch-elements` event with `mode remove`. The `selector`
  argument is the target and the mode is always `:remove`.

  ## Options

  - `:namespace` - Accepted so a removal takes the same options as a patch,
    as in the Go and Clojure SDKs. It is sent, and changes nothing: the
    namespace says how to parse new elements and a removal has none.
  - `:use_view_transitions` - Enable View Transitions API (default: false)
  - `:view_transition_selector` - CSS selector for the element the view
    transition is scoped to. Sent only with `use_view_transitions: true`. See
    "Scoped view transitions" in `patch/3`.
  - `:event_id` - Event ID for client tracking
  - `:retry` - Retry duration in milliseconds

  `:selector` and `:mode` are not accepted and raise `ArgumentError`. Use
  `patch/3` to choose them yourself. Any other option raises too.

  ## Example

      conn
      |> Dstar.Elements.remove(".temporary")
      |> Dstar.Elements.remove("#old-content")

  """
  @spec remove(Plug.Conn.t(), String.t(), [
          {:namespace, :html | :svg | :mathml}
          | {:use_view_transitions, boolean()}
          | {:view_transition_selector, String.t()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def remove(conn, selector, opts \\ []) when is_binary(selector) do
    reject_helper_opts!(
      opts,
      "Dstar.Elements.remove/3",
      @remove_opts,
      "removes the elements matching its selector argument"
    )

    send_patch(conn, nil, [selector: selector, mode: :remove] ++ opts)
  end

  @doc """
  Appends `html` as the last child of `container`.

  The fast path for create-events on a **plain, unfiltered feed**. If the
  list is filtered, sorted or paginated, the stream cannot know this tab's
  view state — use `Dstar.Signals.nudge/3` instead. See the
  [Live collections](live-collections.html) guide.

  The `container` argument is the selector and the mode is always `:append`.

  ## Options

  - `:namespace` - Element namespace: `:html`, `:svg`, `:mathml` (default: :html)
  - `:use_view_transitions` - Enable View Transitions API (default: false)
  - `:view_transition_selector` - CSS selector for the element the view
    transition is scoped to. Sent only with `use_view_transitions: true`. See
    "Scoped view transitions" in `patch/3`.
  - `:event_id` - Event ID for client tracking
  - `:retry` - Retry duration in milliseconds

  `:selector` and `:mode` are not accepted and raise `ArgumentError`. Use
  `patch/3` to choose them yourself. Any other option raises too.

  ## Example

      conn |> Dstar.Elements.append(post_row(%{post: post}), "#posts")

  """
  @spec append(
          Plug.Conn.t(),
          String.t() | Phoenix.HTML.safe() | Phoenix.HTML.Safe.t(),
          String.t(),
          [
            {:namespace, :html | :svg | :mathml}
            | {:use_view_transitions, boolean()}
            | {:view_transition_selector, String.t()}
            | {:event_id, String.Chars.t()}
            | {:retry, non_neg_integer()}
          ]
        ) :: Plug.Conn.t()
  def append(conn, html, container, opts \\ []) when is_binary(container) do
    reject_helper_opts!(
      opts,
      "Dstar.Elements.append/4",
      @insert_opts,
      "appends to its container argument"
    )

    send_patch(conn, html, [selector: container, mode: :append] ++ opts)
  end

  @doc """
  Morphs the element whose DOM `id` matches the root element of `html`.

  Sends no selector, so Datastar targets by id, and always uses the default
  outer morph.

  > #### Dropped when absent {: .warning}
  >
  > If the tab has no element with that id, Datastar logs
  > `PatchElementsNoTargetsFound` and drops the patch — a row this tab never
  > rendered stays absent. That is fine for a plain feed; when it is not
  > (filtered, sorted or paginated lists), use `Dstar.Signals.nudge/3`.

  ## Options

  - `:namespace` - Element namespace: `:html`, `:svg`, `:mathml` (default: :html)
  - `:use_view_transitions` - Enable View Transitions API (default: false)
  - `:view_transition_selector` - CSS selector for the element the view
    transition is scoped to. Sent only with `use_view_transitions: true`. See
    "Scoped view transitions" in `patch/3`.
  - `:event_id` - Event ID for client tracking
  - `:retry` - Retry duration in milliseconds

  `:selector` and `:mode` are not accepted and raise `ArgumentError`. Use
  `patch/3` to choose them yourself. Any other option raises too.

  ## Example

      conn |> Dstar.Elements.upsert(post_row(%{post: post}))

  """
  @spec upsert(Plug.Conn.t(), String.t() | Phoenix.HTML.safe() | Phoenix.HTML.Safe.t(), [
          {:namespace, :html | :svg | :mathml}
          | {:use_view_transitions, boolean()}
          | {:view_transition_selector, String.t()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: Plug.Conn.t()
  def upsert(conn, html, opts \\ []) do
    reject_helper_opts!(
      opts,
      "Dstar.Elements.upsert/3",
      @insert_opts,
      "morphs the element whose id matches the root of its html"
    )

    send_patch(conn, html, opts)
  end

  @doc """
  Formats an element patch as an SSE event string (for stateless responses).

  Produces the event `patch/3` sends, and accepts the same options:
  `:selector`, `:mode`, `:namespace`, `:use_view_transitions`,
  `:view_transition_selector`, `:event_id` and `:retry`. Any other option
  raises `ArgumentError`.

  ## Example

      format_patch("<div id=\\"feed\\">content</div>")
      format_patch("<div>content</div>", selector: "#target")
      format_patch("<circle r='10'/>", selector: "#svg", namespace: :svg)

  """
  @spec format_patch(String.t() | Phoenix.HTML.safe() | Phoenix.HTML.Safe.t() | nil, [
          {:selector, String.t()}
          | {:mode, :outer | :inner | :remove | :replace | :prepend | :append | :before | :after}
          | {:namespace, :html | :svg | :mathml}
          | {:use_view_transitions, boolean()}
          | {:view_transition_selector, String.t()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: String.t()
  def format_patch(html, opts \\ []) do
    Options.reject_unknown!(opts, "Dstar.Elements.format_patch/2", @patch_opts)
    format(html, opts)
  end

  @doc """
  Formats an element removal as an SSE event string (for stateless responses).

  Produces the event `remove/3` sends, and accepts the same options:
  `:namespace`, `:use_view_transitions`, `:view_transition_selector`,
  `:event_id` and `:retry`. `:selector` and `:mode` are not accepted and raise
  `ArgumentError`. Use `format_patch/2` to choose them yourself. Any other
  option raises too.

  ## Example

      format_remove("#target")
      # => "event: datastar-patch-elements\\ndata: selector #target\\ndata: mode remove\\n\\n"

  """
  @spec format_remove(String.t(), [
          {:namespace, :html | :svg | :mathml}
          | {:use_view_transitions, boolean()}
          | {:view_transition_selector, String.t()}
          | {:event_id, String.Chars.t()}
          | {:retry, non_neg_integer()}
        ]) :: String.t()
  def format_remove(selector, opts \\ []) when is_binary(selector) do
    reject_helper_opts!(
      opts,
      "Dstar.Elements.format_remove/2",
      @remove_opts,
      "formats the removal of the elements matching its selector argument"
    )

    format(nil, [selector: selector, mode: :remove] ++ opts)
  end

  # Private helpers

  # The public functions check their options, then build the event here. The
  # single-purpose helpers add :selector and :mode, which their own check
  # rejects, so they call these and not patch/3 or format_patch/2.
  defp send_patch(conn, html, opts) do
    SSE.send_datastar!(conn, @event_type, data_lines(html, opts), opts)
  end

  defp format(html, opts) do
    SSE.format_datastar(@event_type, data_lines(html, opts), opts)
  end

  # :selector and :mode get their own message, which says what to call
  # instead. Every other key the helper does not list gets the shared one.
  defp reject_helper_opts!([], _function, _accepted, _does), do: :ok

  defp reject_helper_opts!(opts, function, accepted, does) do
    if Keyword.keyword?(opts), do: reject_reserved!(opts, function, does)
    Options.reject_unknown!(opts, function, accepted)
  end

  # The single-purpose helpers used to merge their fixed selector and mode
  # *under* the caller's options, so `remove(conn, "#old", selector: "body")`
  # removed the body. Raising, instead of ignoring the option, keeps the
  # mistake visible.
  defp reject_reserved!(opts, function, does) do
    case Enum.filter(@reserved_opts, &Keyword.has_key?(opts, &1)) do
      [] ->
        :ok

      reserved ->
        given = Enum.map_join(reserved, " and ", &inspect/1)

        raise ArgumentError,
              "#{function} does not accept #{given}: it always #{does}. " <>
                "Use Dstar.Elements.patch/3 (or format_patch/2) to choose the " <>
                "selector and mode yourself."
    end
  end

  # The `data:` payload, shared by patch/3 and format_patch/2 — the two
  # differ only in how the event gets framed (chunked onto a conn vs.
  # returned as a string), never in what it contains or what it rejects.
  # These were separate inlined copies until the validation drifted:
  # format_patch/2 accepted an invalid `:mode` that patch/3 rejected, and
  # emitted it on the wire.
  defp data_lines(html, opts) do
    html = if is_nil(html), do: nil, else: to_html_string(html)
    selector = Keyword.get(opts, :selector)
    mode = Keyword.get(opts, :mode, :outer)
    namespace = Keyword.get(opts, :namespace, :html)
    use_view_transitions = Keyword.get(opts, :use_view_transitions, false)
    view_transition_selector = Keyword.get(opts, :view_transition_selector, "")

    unless mode in @valid_modes do
      raise ArgumentError, "Invalid patch mode: #{inspect(mode)}"
    end

    unless namespace in @valid_namespaces do
      raise ArgumentError,
            "Invalid namespace: #{inspect(namespace)}. Must be one of #{inspect(@valid_namespaces)}"
    end

    unless is_binary(view_transition_selector) do
      raise ArgumentError,
            "Invalid :view_transition_selector: #{inspect(view_transition_selector)}. " <>
              "Must be a string"
    end

    if is_nil(html) and mode != :remove do
      raise ArgumentError, "elements content is required unless mode is :remove"
    end

    # SSE strips line breaks from single-valued selectors and repeats the
    # elements key for each line of HTML. Keep the wire order explicit here.
    [
      {"selector", selector},
      {"mode", if(mode != :outer, do: Atom.to_string(mode))},
      {"namespace", if(namespace != :html, do: Atom.to_string(namespace))},
      {"useViewTransition", view_transition(use_view_transitions)},
      {"viewTransitionSelector",
       view_transition_selector(use_view_transitions, view_transition_selector)},
      {"elements", html}
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp view_transition(false), do: nil
  defp view_transition(true), do: "true"

  # The SDK specification sends the selector "if provided and
  # `useViewTransition` is `true`", and the Go and Clojure SDKs do the same:
  # neither sends an empty selector, or any selector without the flag.
  defp view_transition_selector(true, selector) when selector != "", do: selector
  defp view_transition_selector(_use_view_transitions, _selector), do: nil

  defp to_html_string(html) when is_binary(html), do: html

  defp to_html_string({:safe, iodata}), do: IO.iodata_to_binary(iodata)

  defp to_html_string(other) do
    if Code.ensure_loaded?(Phoenix.HTML.Safe) do
      other
      |> then(&apply(Phoenix.HTML.Safe, :to_iodata, [&1]))
      |> IO.iodata_to_binary()
    else
      raise ArgumentError,
            "expected a binary string or {:safe, iodata} tuple, got: #{inspect(other)}"
    end
  end
end
