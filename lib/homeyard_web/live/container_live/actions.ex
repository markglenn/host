defmodule HomeyardWeb.ContainerLive.Actions do
  @moduledoc """
  What the pages with containers have in common: loading them, keeping their
  status up to date, and starting and stopping them.
  """
  import Phoenix.Component, only: [assign: 2, assign: 3]

  alias Homeyard.Containers
  alias Homeyard.Containers.Container
  alias Homeyard.Docker.Workers
  alias Homeyard.Machine
  alias Phoenix.PubSub

  @workers %{
    "start" => Workers.StartContainerWorker,
    "stop" => Workers.StopContainerWorker,
    "restart" => Workers.RestartContainerWorker
  }

  def subscribe, do: PubSub.subscribe(Homeyard.PubSub, "containers:status")

  @doc """
  Runs `start`, `stop` or `restart` in the background.
  """
  def run(action, id) when is_map_key(@workers, action) do
    # There would be nothing left to start it again with
    if action != "stop" or not Machine.own_container?(id),
      do: {:ok, _} = Supervisor.start_link([{@workers[action], id}], strategy: :one_for_one)

    :ok
  end

  def load(socket), do: put_fetched(socket, Containers.fetch_containers())

  @doc """
  Assigns the result of `Containers.fetch_containers/0`.
  """
  def put_fetched(socket, {:ok, containers}) do
    current = Map.new(socket.assigns[:containers] || [], &{&1.id, &1})

    containers =
      containers
      |> Enum.map(&keep_pending(&1, current[&1.id]))
      |> Enum.sort_by(&String.downcase(&1.name))

    assign(socket, containers: containers, docker_error: false)
  end

  def put_fetched(socket, {:error, _reason}) do
    assign(socket, containers: socket.assigns[:containers] || [], docker_error: true)
  end

  def put_status(socket, id, status) do
    containers =
      Enum.map(socket.assigns.containers, fn container ->
        if container.id == id, do: %{container | status: to_string(status)}, else: container
      end)

    socket = assign(socket, :containers, containers)

    # Docker only lists the ports of containers that are running
    if to_string(status) == "running", do: load(socket), else: socket
  end

  # Docker calls a container running until it has stopped
  defp keep_pending(%Container{status: "running"} = container, %Container{status: status})
       when status in ["stopping", "restarting"],
       do: %{container | status: status}

  defp keep_pending(container, _current), do: container
end
