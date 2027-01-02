defmodule Homeyard.FakeService do
  @moduledoc """
  A web service for the widgets, that answers with what a function returns.

  The function gets the `Plug.Conn`, and returns the status, body and optionally
  headers. A body that isn't text is sent as JSON.
  """
  import ExUnit.Callbacks

  @behaviour Plug

  @spec start((Plug.Conn.t() -> {pos_integer(), any()} | {pos_integer(), any(), list()})) ::
          String.t()
  def start(respond) do
    id = System.unique_integer()

    server =
      start_supervised!(
        {Bandit, plug: {__MODULE__, respond}, ip: {127, 0, 0, 1}, port: 0, startup_log: false},
        id: id
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end

  @impl true
  def init(respond), do: respond

  @impl true
  def call(conn, respond) do
    {status, body, headers} =
      case respond.(conn) do
        {status, body} -> {status, body, []}
        result -> result
      end

    body = if is_binary(body), do: body, else: Jason.encode!(body)
    conn |> Plug.Conn.merge_resp_headers(headers) |> Plug.Conn.send_resp(status, body)
  end
end
