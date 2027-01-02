defmodule Homeyard.Docker.TtyClient do
  @moduledoc """
  Runs a shell in a container, for the process that started it.

  That process receives `{:terminal_read, data}` for output, and
  `:terminal_closed` when the shell ends. When the process exits, the shell is
  ended too, as Docker keeps it running after the connection is closed.
  """
  use GenServer, restart: :temporary

  require Logger

  alias Homeyard.Containers.Container
  alias Homeyard.Docker.Client

  @timeout :timer.seconds(5)

  @type size :: {cols :: pos_integer(), rows :: pos_integer()}

  @doc """
  Starts a shell. The error is a message that can be shown to the user.
  """
  @spec start_link(Container.id(), size() | nil) :: {:ok, pid()} | {:error, String.t()}
  def start_link(container_id, size \\ nil) do
    shell_id = Ecto.UUID.generate()

    # This runs in the caller, as a failure in init/1 would also exit the caller
    with {:ok, exec_id} <- Client.create_shell(container_id, shell_id, size),
         {:ok, socket, output} <- attach(exec_id) do
      state = %{
        socket: socket,
        container_id: container_id,
        shell_id: shell_id,
        exec_id: exec_id,
        listening_pid: self(),
        closed: false
      }

      {:ok, pid} = GenServer.start_link(__MODULE__, state)
      :ok = :gen_tcp.controlling_process(socket, pid)
      send(pid, {:attached, output})

      {:ok, pid}
    end
  end

  @spec write(pid(), binary()) :: :ok
  def write(client, data), do: GenServer.cast(client, {:write, data})

  @spec resize(pid(), size()) :: :ok
  def resize(client, size), do: GenServer.cast(client, {:resize, size})

  @impl true
  def init(state) do
    # Needed for terminate/2 to run when the listening process exits
    Process.flag(:trap_exit, true)

    {:ok, state}
  end

  @impl true
  def handle_cast({:write, data}, state) do
    # When this fails, the closed message follows
    _ = :gen_tcp.send(state.socket, data)

    {:noreply, state}
  end

  def handle_cast({:resize, size}, state) do
    with {:error, reason} <- Client.resize_shell(state.exec_id, size) do
      Logger.debug("Could not resize the terminal: #{reason}")
    end

    {:noreply, state}
  end

  @impl true
  def handle_info({:attached, output}, state) do
    # Output that arrived together with the headers
    if output != "", do: send(state.listening_pid, {:terminal_read, output})

    case :inet.setopts(state.socket, active: true) do
      :ok -> {:noreply, state}
      {:error, _reason} -> closed(state)
    end
  end

  def handle_info({:tcp, _socket, data}, state) do
    send(state.listening_pid, {:terminal_read, data})

    {:noreply, state}
  end

  def handle_info({:tcp_closed, _socket}, state), do: closed(state)
  def handle_info({:tcp_error, _socket, _reason}, state), do: closed(state)

  def handle_info(message, state) do
    Logger.warning("Received unknown message: #{inspect(message)}")
    {:noreply, state}
  end

  @impl true
  def terminate(_reason, %{closed: true}), do: :ok

  def terminate(_reason, state) do
    with {:error, reason} <- Client.end_shell(state.container_id, state.shell_id) do
      Logger.warning("Could not end the shell in #{state.container_id}: #{reason}")
    end
  end

  defp closed(state) do
    send(state.listening_pid, :terminal_closed)

    {:stop, :normal, %{state | closed: true}}
  end

  # Starts the shell, and turns the connection into its input and output
  defp attach(exec_id) do
    options = [:binary, packet: :raw, active: false]

    case :gen_tcp.connect({:local, Client.socket_path()}, 0, options, @timeout) do
      {:ok, socket} ->
        with :ok <- :gen_tcp.send(socket, start_request(exec_id)),
             {:ok, output} <- receive_headers(socket, "") do
          {:ok, socket, output}
        else
          {:error, reason} ->
            :gen_tcp.close(socket)
            {:error, Client.error_message(reason)}
        end

      {:error, reason} ->
        {:error, Client.error_message(reason)}
    end
  end

  defp start_request(exec_id) do
    body = Jason.encode!(%{"Detach" => false, "Tty" => true})

    [
      "POST /exec/#{exec_id}/start HTTP/1.1\r\n",
      "Host: localhost\r\n",
      "Content-Type: application/json\r\n",
      "Content-Length: #{byte_size(body)}\r\n",
      "Upgrade: tcp\r\n",
      "Connection: Upgrade\r\n",
      "\r\n",
      body
    ]
  end

  defp receive_headers(socket, buffer) do
    with {:ok, data} <- :gen_tcp.recv(socket, 0, @timeout) do
      buffer = buffer <> data

      case String.split(buffer, "\r\n\r\n", parts: 2) do
        ["HTTP/1.1 101" <> _, output] -> {:ok, output}
        ["HTTP/1.1 200" <> _, output] -> {:ok, output}
        [_headers, body] -> {:error, decode_error(body)}
        [_incomplete] -> receive_headers(socket, buffer)
      end
    end
  end

  defp decode_error(body) do
    case Jason.decode(body) do
      {:ok, error} -> error
      {:error, _} -> :unexpected_response
    end
  end
end
