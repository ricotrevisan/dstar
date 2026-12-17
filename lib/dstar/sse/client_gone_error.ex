defmodule Dstar.SSE.ClientGoneError do
  @moduledoc false

  # Raised by the `!` writes in `Dstar.SSE` when the adapter reports that the
  # client has gone (the `@client_gone` reasons there). `Dstar.Page.Plug`,
  # `Dstar.Plugs.Dispatch` and `Dstar.Stream.run/2` rescue it and end the
  # request quietly, so the handler stops at the write that failed.
  #
  # Internal on purpose: nothing a user writes needs to rescue it. Cleanup
  # belongs in `try/after`, `:disconnect` or `handle_disconnect/1`, and code
  # that wants to carry on after a failed write uses `Dstar.SSE.send_event/4`
  # or `Dstar.check_connection/1`. Making it public later is an addition;
  # taking it back would not be.
  #
  # `conn` is the conn the failed write was given, the newest one the request
  # has. The rescuers hand it back to the adapter, which closes the response
  # with it. Inspect leaves it out so a log or error tracker that inspects the
  # exception does not copy the request into its report.
  #
  # `plug_status` covers a plain controller that lets it escape: by default
  # Bandit and Plug.Cowboy log an exception that leaves a plug only when its
  # `Plug.Exception` status is a 5xx. 499 is nginx's "client closed
  # request". The response has already started, so no adapter sends it.
  @derive {Inspect, except: [:conn]}
  defexception [:reason, :conn, plug_status: 499]

  @impl true
  def message(%{reason: reason}) do
    "the client closed the connection before the SSE event was sent: #{inspect(reason)}"
  end
end
