defmodule Homeyard.Docker.EventWatcher do
  @moduledoc """
  Watches for Docker events and broadcasts them to the PubSub.

  When the connection ends, such as when Docker restarts, it keeps trying to
  reconnect. Events are missed while disconnected, so `:containers_refresh` is
  broadcast on every connection to have subscribers reload their containers.
  """
  use GenServer

  require Logger
  alias Phoenix.PubSub

  @retry_after :timer.seconds(2)

  # Docker leaves out the others. There are many, such as three for each time that
  # it checks the health of a container.
  @filters %{type: ["container"], event: ["start", "stop", "kill", "die"]}

  @type state :: %{
          socket: String.t() | nil,
          task_pid: pid() | nil,
          status: :connecting | :connected | :disconnected,
          retry_after: non_neg_integer()
        }

  def start_link(socket \\ nil) do
    GenServer.start_link(__MODULE__, %{socket: socket}, name: __MODULE__)
  end

  @impl true
  def init(%{socket: socket} = args) do
    # The event stream is linked, and its exit is what triggers a reconnect
    Process.flag(:trap_exit, true)

    state = %{
      socket: socket,
      task_pid: nil,
      status: :connecting,
      retry_after: Map.get(args, :retry_after, @retry_after)
    }

    {:ok, start_watcher(state)}
  end

  @impl true
  def handle_call({:watch, socket}, _from, state) do
    if state.task_pid do
      Logger.info("Stopping existing event watcher")
      Process.exit(state.task_pid, :kill)
    end

    {:reply, :ok, start_watcher(%{state | socket: socket, task_pid: nil, status: :connecting})}
  end

  @impl true
  def handle_info({:connected, pid}, %{task_pid: pid} = state) do
    Logger.info("Watching for Docker events")
    PubSub.broadcast(Homeyard.PubSub, "containers:status", :containers_refresh)

    {:noreply, %{state | status: :connected}}
  end

  def handle_info({:EXIT, pid, reason}, %{task_pid: pid} = state) do
    # Only log the first failure, not every retry
    if state.status != :disconnected do
      Logger.warning("Lost connection to Docker events, reconnecting: #{inspect(reason)}")
    end

    Process.send_after(self(), :reconnect, state.retry_after)

    {:noreply, %{state | task_pid: nil, status: :disconnected}}
  end

  def handle_info(:reconnect, %{task_pid: nil} = state), do: {:noreply, start_watcher(state)}

  # Messages from a stream that has since been replaced
  def handle_info(_message, state), do: {:noreply, state}

  def watch(socket \\ "/var/run/docker.sock"), do: GenServer.call(__MODULE__, {:watch, socket})

  @spec start_watcher(state()) :: state()
  defp start_watcher(%{socket: nil} = state) do
    Logger.info("No socket provided for Docker event watcher")
    state
  end

  defp start_watcher(%{socket: socket} = state) do
    watcher = self()
    {:ok, pid} = Task.start_link(fn -> stream_events(socket, watcher) end)

    %{state | task_pid: pid}
  end

  defp stream_events(socket, watcher) do
    client =
      Tesla.client(
        [Tesla.Middleware.JSON],
        {Homeyard.Docker.FinchAdapter, name: Homeyard.Finch, unix_socket: socket}
      )

    # Docker sends nothing while idle, so the stream must not time out
    adapter_opts = [response: :stream, receive_timeout: :infinity]

    url = "http://localhost/events?" <> URI.encode_query(filters: Jason.encode!(@filters))

    case Tesla.get(client, url, opts: [adapter: adapter_opts]) do
      {:ok, %{status: 200, body: body}} ->
        send(watcher, {:connected, self()})
        Enum.each(body, &container_event/1)

      {:ok, %{status: status}} ->
        exit({:shutdown, {:unexpected_status, status}})

      {:error, reason} ->
        exit({:shutdown, reason})
    end
  end

  defp container_event(%{
         "Type" => "container",
         "Action" => "stop",
         "Actor" => %{"ID" => container_id}
       }) do
    Logger.info("Container stopped: #{container_id}")

    PubSub.broadcast(
      Homeyard.PubSub,
      "containers:status",
      {:container_status_update, {container_id, :exited}}
    )
  end

  defp container_event(%{
         "Type" => "container",
         "Action" => "kill",
         "Actor" => %{"ID" => container_id}
       }) do
    Logger.info("Container stopping: #{container_id}")

    PubSub.broadcast(
      Homeyard.PubSub,
      "containers:status",
      {:container_status_update, {container_id, :stopping}}
    )
  end

  defp container_event(%{
         "Type" => "container",
         "Action" => "start",
         "Actor" => %{"ID" => container_id}
       }) do
    Logger.info("Container started: #{container_id}")

    PubSub.broadcast(
      Homeyard.PubSub,
      "containers:status",
      {:container_status_update, {container_id, :running}}
    )
  end

  defp container_event(%{
         "Type" => "container",
         "Action" => "die",
         "Actor" => %{"ID" => container_id}
       }) do
    Logger.info("Container stopped: #{container_id}")

    PubSub.broadcast(
      Homeyard.PubSub,
      "containers:status",
      {:container_status_update, {container_id, :exited}}
    )
  end

  defp container_event(_event), do: :ok
end
