# Error Handling Patterns for Dstar

Practical patterns for handling errors in Dstar SSE handlers, including validation errors, crashes, streaming failures, and client-side display.

---

## 0. Authorization before SSE

On `Dstar.Page`, `handle_event/3` and `handle_connect/2` run *after*
`Dstar.SSE.start/1`. A 401/403 from those callbacks is too late — the
response is already a chunked 200.

Use optional `authorize/2` to reject with a normal status. `mount/2`
does not run on event or stream POSTs; a check only there is not a
boundary. The router pipeline is still the place for session-wide
authentication.

```elixir
def authorize(conn, {:event, "delete:" <> id}) do
  case Items.fetch_for_user(conn.assigns.current_user, id) do
    {:ok, item} -> assign(conn, :item, item)
    :error ->
      conn
      |> Plug.Conn.send_resp(403, "Forbidden")
      |> Plug.Conn.halt()
  end
end

def authorize(conn, {:event, _event}), do: conn

def authorize(conn, {:stream, _params}) do
  if conn.assigns[:current_user] do
    conn
  else
    conn
    |> Plug.Conn.send_resp(401, "Unauthorized")
    |> Plug.Conn.halt()
  end
end
```

In component handlers, authorize the record before the first patch or
explicit `start/1` to return a normal 401/403. Interpolating an id
into the event name is not an authorization check.

---

## 0.5 Keyed stream claim failures

`Dstar.start_stream/2,3` fails closed for a valid `tabId`: if the opt-in
`Dstar.Utility.StreamRegistry` cannot atomically claim the key, it returns a
halted plain-text 503 conn and does **not** start SSE. Missing or
invalid `tabId` is different — it is the intentional unkeyed rollout fallback.

`Dstar.Stream.open(conn, key: scope_key)` surfaces that 503 (and 400/413 for
unreadable signals) as `{:error, conn}`, so `:connect` and the loop never run.
`Dstar.Stream.run/2` releases the exact ownership generation before
`:disconnect`, also when a callback raises, so stale escalation cannot kill
a reused keep-alive process. `Dstar.Page` runs on it: `handle_connect/2`
never runs after claim failure, and release happens before
`handle_disconnect/1`. A
lower-level `Dstar.start_stream/2,3` loop must check `conn.halted` before
subscribing and release the claim itself.

---

## 1. Rescue in Handlers

Wrap handler logic in explicit error handling. Send error signals back to the client on failure.

The first patch starts SSE, so the handlers below work as `Dstar.Page`, `Dstar.Component` and `Dstar.Plugs.Dispatch` handlers alike. `Dstar.start/1` is not safe to call twice: a `Dstar.Page` has already started SSE before `handle_event/3` runs, and a second start raises `Plug.Conn.AlreadySentError`.

### Basic Pattern with Expected Errors

```elixir
# List every field the form can show an error for
@no_errors %{name: "", email: ""}

def handle_event(conn, "save_user", signals) do
  case MyApp.Users.create_user(signals) do
    {:ok, user} ->
      conn
      |> Dstar.patch_signals(%{success: "User created!", errors: @no_errors, user_id: user.id})
      
    {:error, %Ecto.Changeset{} = changeset} ->
      errors = changeset |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
      conn
      |> Dstar.patch_signals(%{success: false, errors: Map.merge(@no_errors, errors)})
  end
end
```

Datastar merges a signal patch into the signals the browser already has, so
`errors: %{}` changes nothing and the old messages stay on screen. Send every
field, with `""` for a field that has no error. Section 6 shows the template
that reads them.

### External API Failures

```elixir
def handle_event(conn, "check_stock", %{"sku" => sku}) do
  case ExternalAPI.check_inventory(sku) do
    {:ok, %{available: true, quantity: qty}} ->
      conn
      |> Dstar.patch_signals(%{
        stock_available: true,
        quantity: qty,
        error: ""
      })
      
    {:ok, %{available: false}} ->
      conn
      |> Dstar.patch_signals(%{
        stock_available: false,
        error: "Out of stock"
      })
      
    {:error, :timeout} ->
      conn
      |> Dstar.patch_signals(%{
        stock_available: false,
        error: "Inventory service unavailable. Please try again."
      })
      
    {:error, reason} ->
      Logger.warning("Inventory check failed for #{sku}: #{inspect(reason)}")
      conn
      |> Dstar.patch_signals(%{
        stock_available: false,
        error: "Could not check inventory. Please try again."
      })
  end
end
```

The success branch clears the message with `error: ""`. `error: nil` removes
the signal instead: an alert bound to it with `data-show="$error"` stays on
screen and ignores every later error. See `Dstar.Signals.patch/3`.

### Use the latest conn for error patches

Use the latest conn for error patches. If SSE already started, pass the returned chunked conn, not the original one. The original conn cannot tell that headers have already been sent.

---

## 2. Unexpected Errors (Crash Recovery)

Use `try/rescue` for unexpected exceptions. Log server-side, send generic error to client.

### Pattern: Start before the risky code

The `rescue` only has the conn from before the `try`. Make sure that conn has started SSE, or a patch sent inside the `try` leaves it stale. Check `conn.state` instead of calling `Dstar.start/1` unconditionally: a `Dstar.Page` handler gets a conn that is already `:chunked`.

```elixir
def handle_event(conn, "risky_action", signals) do
  conn = if conn.state == :chunked, do: conn, else: Dstar.start(conn)

  try do
    # Risky business logic
    result = perform_complex_operation(signals)
    
    conn
    |> Dstar.patch_signals(%{result: result, error: ""})
  rescue
    e ->
      # Never log raw `signals`, `Exception.message(e)` (MatchError/KeyError
      # embed the failing term), or raw stacktrace argument lists.
      stacktrace =
        Enum.map(__STACKTRACE__, fn
          {m, f, args, loc} when is_list(args) -> {m, f, length(args), loc}
          frame -> frame
        end)

      Logger.error("""
      Handler crashed on risky_action:
        Error: #{inspect(e.__struct__)}
        Stacktrace: #{Exception.format_stacktrace(stacktrace)}
      """)
      
      # SSE started before the `try`, so this conn can still send.
      conn
      |> Dstar.patch_signals(%{
        error: "Something went wrong. Please try again.",
        result: ""
      })
  end
end
```

### Pattern: Validate before starting SSE

Keep the rescue around validation only. The `else` branch runs outside the rescue, so an exception after the first write cannot start a second response.

```elixir
def handle_event(conn, "early_crash", signals) do
  try do
    validate_preconditions!(signals)
  rescue
    e ->
      Logger.error("Validation crashed: #{inspect(e.__struct__)}")
      Dstar.patch_signals(conn, %{error: "Something went wrong. Please try again."})
  else
    _ -> process_and_respond(conn, signals)
  end
end
```

### Helper for Consistent Error Responses

```elixir
defmodule MyAppWeb.EventHelpers do
  require Logger
  
  @doc """
  Wraps a handler block with error recovery.
  
  Usage:
    def handle_event(conn, "action", signals) do
      with_error_recovery(conn, "action", fn conn ->
        conn
        |> process_action(signals)
      end)
    end
  """
  def with_error_recovery(conn, event_name, handler_fn) do
    conn = if conn.state == :chunked, do: conn, else: Dstar.start(conn)

    try do
      handler_fn.(conn)
    rescue
      e ->
        stacktrace =
          Enum.map(__STACKTRACE__, fn
            {m, f, args, loc} when is_list(args) -> {m, f, length(args), loc}
            frame -> frame
          end)

        Logger.error("""
        Event handler crashed:
          Event: #{event_name}
          Error: #{inspect(e.__struct__)}
          Stacktrace: #{Exception.format_stacktrace(stacktrace)}
        """)
        
        Dstar.patch_signals(conn, %{
          error: "An unexpected error occurred. Please try again.",
          loading: false
        })
    end
  end
end
```

---

## 3. Streaming Loop Error Handling

What happens when a send fails in a streaming loop? How to detect disconnections and clean up resources.

Prefer `Dstar.Stream.run/2`, or `handle_connect/2` and `handle_info/2` on a `Dstar.Page`. Both own the loop, probe the connection every `:idle_check` ms and clean up on every exit. The loops below are the lower-level path for a plain controller or Dispatch handler that must own its `receive`. Such a loop starts SSE itself and learns that the client left only when a write fails, which is why each one also checks the connection in an `after` clause.

### Basic Pattern with Connection Check

```elixir
defmodule MyAppWeb.StreamHandler do
  require Logger
  
  def handle_event(conn, "subscribe_updates", _signals) do
    # Build PubSub topics from server-verified auth state — never subscribe
    # directly to a raw client-supplied topic string from signals.
    topic = "user:#{conn.assigns.current_user.id}:updates"
    Phoenix.PubSub.subscribe(MyApp.PubSub, topic)
    
    conn
    |> Dstar.start()
    |> Dstar.patch_signals(%{subscribed: true})
    |> stream_loop(topic)
  end
  
  defp stream_loop(conn, topic) do
    receive do
      {:update, data} ->
        case Dstar.check_connection(conn) do
          {:ok, conn} ->
            conn = Dstar.patch_signals(conn, %{data: data, last_update: DateTime.utc_now()})
            stream_loop(conn, topic)
            
          {:error, _conn} ->
            Logger.info("Client disconnected from #{topic}")
            cleanup(topic)
            :ok
        end
        
      {:error, error_data} ->
        case Dstar.check_connection(conn) do
          {:ok, conn} ->
            conn = Dstar.patch_signals(conn, %{error: error_data})
            stream_loop(conn, topic)
            
          {:error, _conn} ->
            cleanup(topic)
            :ok
        end
        
    after
      60_000 ->
        # Heartbeat: check if connection is still alive
        case Dstar.check_connection(conn) do
          {:ok, conn} ->
            conn = Dstar.patch_signals(conn, %{heartbeat: DateTime.utc_now()})
            stream_loop(conn, topic)
            
          {:error, _conn} ->
            Logger.info("Connection timeout on #{topic}")
            cleanup(topic)
            :ok
        end
    end
  end
  
  defp cleanup(topic) do
    Phoenix.PubSub.unsubscribe(MyApp.PubSub, topic)
    Logger.debug("Cleaned up subscription to #{topic}")
  end
end
```

### Pattern: Streaming with Graceful Shutdown

```elixir
defmodule MyAppWeb.LiveDataHandler do
  def handle_event(conn, "stream_metrics", _signals) do
    conn
    |> Dstar.start()
    |> Dstar.patch_signals(%{streaming: true})
    |> stream_with_cleanup()
  end

  # `after` runs when the loop returns and when it raises. A raise still
  # propagates, so the crash is logged and reported as usual.
  defp stream_with_cleanup(conn) do
    try do
      stream_loop(conn)
    after
      cleanup()
    end
  end
  
  defp stream_loop(conn) do
    receive do
      {:metric, data} ->
        case Dstar.check_connection(conn) do
          {:ok, conn} ->
            conn
            |> Dstar.patch_signals(%{metric: data})
            |> stream_loop()
            
          {:error, _conn} ->
            :ok  # Exit loop, cleanup in `after` block
        end
        
    after
      30_000 ->
        case Dstar.check_connection(conn) do
          {:ok, conn} -> stream_loop(conn)
          {:error, _conn} -> :ok
        end
    end
  end
  
  defp cleanup do
    # Unsubscribe, release resources, etc.
    :ok
  end
end
```

---

## 4. Page and Dispatch Error Handling

`Dstar.Page` callbacks (`handle_event/3`, `handle_connect/2`, `handle_info/2`) that raise are logged (with stacktrace arguments and sensitive exception fields scrubbed) and re-raised.

On a stream, teardown runs before the re-raise: the `stream_key/1` claim is released, then `handle_disconnect/1` is called once with the conn the failing callback was given. If `handle_connect/2` raised, its assigns are missing, so read them with `conn.assigns[:key]`. A raise inside `handle_disconnect/1` is logged and swallowed. None of this runs when the process is killed outright.

Three cases are not crashes, on a page, a `Dstar.Component` or a `Dstar.Plugs.Dispatch` handler:

- **No clause matches the event.** One warning is logged with the module and the event name, and nothing is re-raised or relayed. The response depends on what has been sent. A page has already answered 200, so its response ends with no events. A component or Dispatch handler has sent nothing, so it answers a plain-text 404. A `FunctionClauseError` raised inside a clause that matched is still logged and re-raised. Add a catch-all `handle_event/3` clause to tell the user:

  ```elixir
  def handle_event(conn, _unknown, _signals) do
    patch_signals(conn, %{error: "That action is not available."})
  end
  ```

- **The module does not define the callback.** A page, component or listed Dispatch module without `handle_event/3` answers its event route with a plain-text 404, and a page without `handle_connect/2` answers its stream route the same way, all before signals are read or SSE starts.

- **The client has gone.** Datastar cancels a request when a newer one from the same element replaces it, as in a debounced search field. A write that fails because the client has gone stops the callback at that write: the code after it does not run, nothing is re-raised or relayed, and nothing is logged above debug level. On a stream, the claim is released and `handle_disconnect/1` runs once, with the conn that write was given. `Dstar.Stream.run/2` does the same for `:connect`, `:info` and `:replaced`. Any other failure to send is still a crash. Under Cowboy a write never fails this way, because Cowboy stops the request process once the client has gone.

`config :dstar, debug_errors: true` is for development only: set it in `config/dev.exs`, never in `config/config.exs`, `config/prod.exs` or `config/runtime.exs`. It also sends the scrubbed exception message and stack trace (module names, file paths, line numbers) to the browser console.

- `true` relays only while the app runs under Mix with `Mix.env() == :dev`. In a release or any other Mix environment nothing is sent and a warning is logged.
- `:force` relays everywhere. Use it only on a development machine reached remotely that runs a release or another Mix environment, never where real users connect.
- The server-side `Logger.error` is the same either way.

`Dstar.Plugs.Dispatch` logs a crashing handler, scrubbed the same way, and re-raises.

### Catching every Dispatch handler crash

A plug placed earlier in a pipeline cannot rescue a handler: its `call/2` has returned before the handler runs. To catch every handler, wrap the plug that calls them.

```elixir
defmodule MyAppWeb.Plugs.DstarErrorHandler do
  @behaviour Plug

  @started {__MODULE__, :response_started}

  @impl Plug
  def init(opts), do: Dstar.Plugs.Dispatch.init(opts)

  @impl Plug
  def call(conn, opts) do
    # Plug runs this callback just before a response starts. A keep-alive
    # process serves many requests, so clear the flag first.
    Process.delete(@started)

    conn
    |> Plug.Conn.register_before_send(fn conn ->
      Process.put(@started, true)
      conn
    end)
    |> Dstar.Plugs.Dispatch.call(opts)
  rescue
    exception ->
      if Process.get(@started) do
        # The handler's conn was lost with the raise and this one is stale,
        # so nothing more can be sent. Rescue inside the handler (section 2)
        # to patch a stream that is already open.
        reraise exception, __STACKTRACE__
      else
        # Dispatch has logged the crash. Returning the conn ends the
        # response cleanly, with the error signal as its only event.
        Dstar.patch_signals(conn, %{
          error: "An unexpected error occurred. Please refresh and try again.",
          loading: false
        })
      end
  end
end
```

The flag is set from `register_before_send/2`, not read from the `{:plug_conn, :sent}` message Plug sends its owner: `Dstar.Stream.run/2` takes that message out of the mailbox, so a stream that crashes later would look as if it had never started.

### Usage in Router

Route to the wrapper instead of `Dstar.Plugs.Dispatch`. It takes the same options.

```elixir
post "/ds/:module/:event", MyAppWeb.Plugs.DstarErrorHandler,
  modules: [MyAppWeb.CounterHandler, MyAppWeb.TodoHandler]
```

### Plug.ErrorHandler and Phoenix error pages

`Plug.ErrorHandler` and Phoenix's `render_errors` also run only when nothing has been sent. They answer with an ordinary error status, not SSE, and then re-raise. Phoenix sends the rendered error body itself, so an error view must not start SSE.

---

## 5. Client-Side Error Display Patterns

### Basic Error/Success Display

```heex
<div data-signals:error="''" data-signals:success="''" data-signals:loading="false">
  <!-- Error alert -->
  <div 
    data-show="$error" 
    data-text="$error" 
    class="alert alert-error"
    role="alert">
  </div>
  
  <!-- Success alert -->
  <div 
    data-show="$success" 
    data-text="$success" 
    class="alert alert-success"
    role="alert">
  </div>
  
  <!-- Your form or content -->
  <form data-on:submit={Dstar.post(MyAppWeb.ProfileHandler, "save")}>
    <!-- Clear errors on interaction -->
    <input 
      type="text" 
      name="name"
      data-on:focus={Dstar.post(MyAppWeb.ProfileHandler, "clear_messages")}>
    
    <button 
      type="submit" 
      data-attr:disabled="$loading">
      <span data-show="!$loading">Save</span>
      <span data-show="$loading">Saving...</span>
    </button>
  </form>
</div>
```

### Handler: Clear Messages Event

```elixir
def handle_event(conn, "clear_messages", _signals) do
  Dstar.patch_signals(conn, %{error: "", success: ""})
end
```

### Auto-Dismiss

Clear the signal in the browser three seconds after it is set. `data-effect`
runs again whenever `$success` changes, so no request is needed:

```heex
<div data-signals:error="''" data-signals:success="''">
  <div 
    data-show="$success" 
    data-text="$success"
    data-effect="$success && setTimeout(() => $success = '', 3000)"
    class="alert alert-success">
  </div>
</div>
```

Or patch a toast element that removes itself. `data-init` runs when the
element is patched in, and `__delay` postpones it:

```elixir
def handle_event(conn, "save", signals) do
  case MyApp.save(signals) do
    {:ok, _} ->
      success_html = """
      <div 
        id="success-toast" 
        class="alert alert-success"
        data-init__delay.3s="el.remove()">
        Saved successfully!
      </div>
      """
      
      conn
      |> Dstar.patch_signals(%{error: ""})
      |> Dstar.patch_elements(success_html, selector: "#toast-container", mode: :inner)

    {:error, _changeset} ->
      Dstar.patch_signals(conn, %{error: "Could not save. Please try again."})
  end
end
```

---

## 6. Validation Error Display

Per-field error display pattern using nested error maps from Ecto changesets.

### Handler: Return Nested Error Map

```elixir
# List every field the form can show an error for
@no_errors %{name: "", email: "", password: ""}

def handle_event(conn, "save_profile", signals) do
  case MyApp.Users.update_profile(signals) do
    {:ok, user} ->
      conn
      |> Dstar.patch_signals(%{
        success: "Profile updated!",
        errors: @no_errors,
        user: serialize_user(user)
      })
      
    {:error, %Ecto.Changeset{} = changeset} ->
      # Transform errors to nested map: %{field_name: ["error1", "error2"]}
      errors = 
        changeset
        |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
          Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
            opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
          end)
        end)
      
      conn
      |> Dstar.patch_signals(%{
        success: "",
        errors: Map.merge(@no_errors, errors)
      })
  end
end
```

Both branches send every field. Datastar merges a signal patch into the
signals the browser already has: `errors: %{}` changes nothing, and
`errors: %{email: [...]}` alone leaves an earlier `errors.name` in place. A
field with no error gets `""`, which hides its message.

### Template: Per-Field Errors

```heex
<form 
  data-on:submit={Dstar.post(MyAppWeb.ProfileHandler, "save_profile")}
  data-signals:errors="{}"
  data-signals:success="''">
  
  <!-- Success message -->
  <div data-show="$success" class="alert alert-success" data-text="$success"></div>
  
  <!-- Name field with error -->
  <div class="form-group">
    <label for="name">Name</label>
    <input 
      id="name"
      type="text" 
      name="name"
      data-bind:name
      data-class:error="$errors.name">
    
    <div 
      data-show="$errors.name" 
      data-text="$errors.name?.[0]"
      class="error-message">
    </div>
  </div>
  
  <!-- Email field with error -->
  <div class="form-group">
    <label for="email">Email</label>
    <input 
      id="email"
      type="email" 
      name="email"
      data-bind:email
      data-class:error="$errors.email">
    
    <div 
      data-show="$errors.email"
      data-text="$errors.email?.[0]"
      class="error-message">
    </div>
  </div>
  
  <!-- Password field with multiple possible errors -->
  <div class="form-group">
    <label for="password">Password</label>
    <input 
      id="password"
      type="password" 
      name="password"
      data-bind:password
      data-class:error="$errors.password">
    
    <!-- Show all password errors if multiple -->
    <div
      data-show="$errors.password"
      data-text="($errors.password || []).join(', ')"
      class="error-message">
    </div>
  </div>
  
  <button type="submit">Save Profile</button>
</form>
```

### Alternative: Error Summary

Show all errors in a summary block. `datastar.js` has no loop attribute, so
the handler renders the list and patches it as an element:

```heex
<form 
  data-on:submit={Dstar.post(MyAppWeb.ProfileHandler, "save_profile")}
  data-signals:success="''">
  
  <!-- Error summary: the handler morphs this element by its id -->
  <div id="error-summary"></div>
  
  <!-- Form fields... -->
</form>
```

```elixir
# In the handler: `errors` is the map built above, or %{} after a success
Dstar.upsert_elements(conn, error_summary(%{errors: errors}))

# A Phoenix.Component function
def error_summary(assigns) do
  ~H"""
  <div id="error-summary">
    <div :if={@errors != %{}} class="alert alert-error">
      <h4>Please fix the following errors:</h4>
      <ul>
        <li :for={{field, msgs} <- @errors}>
          <strong>{field}</strong>: {Enum.join(msgs, ", ")}
        </li>
      </ul>
    </div>
  </div>
  """
end
```

### CSS for Error States

```css
.form-group input.error,
.form-group select.error,
.form-group textarea.error {
  border-color: #dc2626;
  background-color: #fef2f2;
}

.error-message {
  color: #dc2626;
  font-size: 0.875rem;
  margin-top: 0.25rem;
}

.alert {
  padding: 1rem;
  border-radius: 0.375rem;
  margin-bottom: 1rem;
}

.alert-error {
  background-color: #fef2f2;
  border: 1px solid #fecaca;
  color: #991b1b;
}

.alert-success {
  background-color: #f0fdf4;
  border: 1px solid #bbf7d0;
  color: #166534;
}
```

---

## Summary

**Key Principles:**

1. **Expected errors** (validation, business logic): Handle explicitly with `case` or pattern matching, send structured error signals
2. **Unexpected errors**: Wrap in `try/rescue`, log server-side, send generic error message to client
3. **Streaming loops**: Use `Dstar.check_connection/1` before every send and on a timer, clean up resources on disconnect
4. **Dispatch level**: Wrap `Dstar.Plugs.Dispatch` to answer crashes that happen before SSE starts; rescue inside the handler for the rest
5. **Client side**: Initialize error/success signals to empty, show conditionally, clear on next interaction
6. **Validation errors**: Return nested maps matching form field names, display per-field with `data-show`

**Remember:**
- The first patch starts SSE. `Dstar.start/1` raises if SSE has already started, so never call it twice or in a `Dstar.Page` handler; check `conn.state` when a handler must start before a `try`.
- Once SSE has started, every `Dstar.patch_*` call on the returned conn sends another chunk of the same response
- Always log unexpected errors with context (event name, scrubbed stacktrace) — never log raw `signals` or unscrubbed stacktrace argument lists (they carry `csrf`, cookies, and form secrets)
- A hand-written loop learns that the client left only when it writes, so write on a timer: an `after` clause that calls `check_connection/1`. `Dstar.Stream.run/2` and `Dstar.Page` streams do this for you every `:idle_check` ms.
