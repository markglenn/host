defmodule HostWeb.TerminalSessionChannel do
  use HostWeb, :channel

  alias Host.Docker.Client
  alias Host.Docker.TtyClient

  @impl true
  # Handle joining the shell session topic
  def join("terminal:shell:" <> _topic, %{"container_id" => container_id} = payload, socket) do
    case TtyClient.start_link(container_id, size(payload)) do
      {:ok, tty_client} -> {:ok, assign(socket, tty_client: tty_client)}
      {:error, reason} -> {:error, %{reason: reason}}
    end
  end

  # Handle joining the logs topic
  def join("terminal:logs:" <> _topic, %{"container_id" => container_id}, socket) do
    Client.watch_logs(container_id)

    {:ok, socket}
  end

  @impl true
  def handle_in("write", %{"data" => data}, %{assigns: %{tty_client: tty_client}} = socket) do
    TtyClient.write(tty_client, data)
    {:noreply, socket}
  end

  def handle_in("resize", payload, %{assigns: %{tty_client: tty_client}} = socket) do
    if size = size(payload), do: TtyClient.resize(tty_client, size)
    {:noreply, socket}
  end

  # Logs are read only
  def handle_in(event, _payload, socket) when event in ["write", "resize"],
    do: {:noreply, socket}

  @impl true
  def handle_info({:terminal_read, data}, socket) do
    # Output can be any bytes, and may split a character, so don't send it as JSON
    push(socket, "read", {:binary, data})
    {:noreply, socket}
  end

  def handle_info(:terminal_closed, socket) do
    push(socket, "closed", %{})
    {:stop, :normal, socket}
  end

  defp size(%{"cols" => cols, "rows" => rows})
       when is_integer(cols) and is_integer(rows) and cols > 0 and rows > 0,
       do: {cols, rows}

  defp size(_payload), do: nil
end
