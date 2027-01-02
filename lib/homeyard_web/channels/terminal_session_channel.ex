defmodule HomeyardWeb.TerminalSessionChannel do
  use HomeyardWeb, :channel

  alias Homeyard.Docker.Client
  alias Homeyard.Terminals

  @impl true
  # Handle joining the shell session topic. After a lost connection, the browser asks
  # for the shell that it had with `resume`, and doesn't want another one instead.
  def join("terminal:shell:" <> id, %{"container_id" => container_id} = payload, socket) do
    opts = [resume: payload["resume"] == true, place: place(payload)]

    case Terminals.open(id, container_id, size(payload), opts) do
      {:ok, session} -> {:ok, assign(socket, session: session)}
      {:error, reason} -> {:error, %{reason: reason}}
    end
  end

  # Handle joining the logs topic
  def join("terminal:logs:" <> _topic, %{"container_id" => container_id}, socket) do
    Client.watch_logs(container_id)

    {:ok, socket}
  end

  @impl true
  def handle_in("write", %{"data" => data}, %{assigns: %{session: session}} = socket) do
    Terminals.write(session, data)
    {:noreply, socket}
  end

  def handle_in("resize", payload, %{assigns: %{session: session}} = socket) do
    if size = size(payload), do: Terminals.resize(session, size)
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

  def handle_info({:terminal_replay, data}, socket) do
    push(socket, "replay", {:binary, data})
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

  defp place(%{"tab" => tab, "direction" => direction})
       when is_binary(tab) and byte_size(tab) in 1..64 and direction in ["row", "column"],
       do: %{tab: tab, direction: String.to_existing_atom(direction)}

  defp place(_payload), do: nil
end
