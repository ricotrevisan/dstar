defmodule Dstar.Callback do
  @moduledoc false

  # The rules `Dstar.Plugs.Dispatch` and `Dstar.Page.Plug` share for a request
  # the app's module has no code for. They live in the functional core, so
  # this module must not depend on Phoenix.
  #
  # - The callback is not defined: plain-text 404, before anything is sent.
  # - No clause of `handle_event/3` matches: one warning, no re-raise. The
  #   caller ends the response with whatever it can still send.

  require Logger
  import Plug.Conn

  # function_exported?/3 alone returns false for modules the code server
  # has not loaded yet, so under lazy loading (dev/test, fresh VM) the
  # first request would silently skip a callback or answer 404.
  @spec exported?(module(), atom(), arity()) :: boolean()
  def exported?(module, fun, arity) do
    Code.ensure_loaded?(module) and function_exported?(module, fun, arity)
  end

  # True when the head of the module's own callback failed to match. A
  # FunctionClauseError from anything the callback calls is a crash.
  @spec own_clause_miss?(%FunctionClauseError{}, module(), atom(), arity()) :: boolean()
  def own_clause_miss?(%FunctionClauseError{} = exception, module, callback, arity) do
    exception.module == module and exception.function == callback and exception.arity == arity
  end

  # The name is the client's: inspected so it cannot forge log lines, and
  # truncated so it cannot flood them.
  @spec warn_unknown_event(module(), module(), term()) :: :ok
  def warn_unknown_event(plug, module, event) do
    Logger.warning(
      "#{inspect(plug)}: no #{inspect(module)}.handle_event/3 clause matched event " <>
        inspect(event, printable_limit: 100)
    )
  end

  @spec not_found(Plug.Conn.t()) :: Plug.Conn.t()
  def not_found(conn) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(404, "Not found")
  end
end
