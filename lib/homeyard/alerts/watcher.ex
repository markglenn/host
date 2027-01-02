defmodule Homeyard.Alerts.Watcher do
  @moduledoc """
  Looks at the containers every few seconds, and when one of them starts or stops.

  Only that shows all problems, as Docker restarts one that crashes within a moment,
  and doesn't tell about the health of containers without sending far more events.
  """
  use GenServer

  alias Homeyard.Alerts
  alias Homeyard.Alerts.Tracker
  alias Homeyard.Apps
  alias Homeyard.Containers
  alias Phoenix.PubSub

  @every :timer.seconds(15)
  # When the internet is gone for a moment, or the router is what restarted
  @waits [:timer.seconds(20), :timer.minutes(2), :timer.minutes(10)]

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    if Keyword.get(opts, :watch, config()),
      do: {:ok, start(opts), {:continue, :check}},
      else: :ignore
  end

  defp config, do: Application.get_env(:homeyard, Alerts, [])[:watch] != false

  defp start(opts) do
    PubSub.subscribe(Homeyard.PubSub, "containers:status")

    %{
      tracker: Tracker.new(Enum.filter(Alerts.list(), &is_nil(&1.ended_at))),
      stopped: MapSet.new(),
      died: MapSet.new(),
      timer: nil,
      waits: opts[:waits] || @waits
    }
  end

  @impl true
  def handle_continue(:check, state), do: {:noreply, check(state)}

  @impl true
  def handle_info(:check, state), do: {:noreply, check(state)}
  def handle_info(:containers_refresh, state), do: {:noreply, check(state)}

  # Docker says so before it stops one that was asked to, but not before a crash
  def handle_info({:container_status_update, {id, :stopping}}, state),
    do: {:noreply, %{state | stopped: MapSet.put(state.stopped, id)}}

  def handle_info({:container_status_update, {id, :exited}}, state) do
    died = if id in state.stopped, do: state.died, else: MapSet.put(state.died, id)
    {:noreply, check(%{state | died: died})}
  end

  def handle_info({:container_status_update, {id, :running}}, state),
    do: {:noreply, check(%{state | stopped: MapSet.delete(state.stopped, id)})}

  def handle_info(_message, state), do: {:noreply, state}

  defp check(state) do
    if state.timer, do: Process.cancel_timer(state.timer)
    state = %{state | timer: Process.send_after(self(), :check, @every)}

    case Containers.fetch_containers() do
      {:ok, containers} ->
        {tracker, events} =
          Tracker.update(state.tracker, containers, DateTime.utc_now(:second),
            died: state.died,
            stopped: state.stopped,
            busy: busy(containers)
          )

        Enum.each(events, &handle(&1, state.waits))
        ids = MapSet.new(containers, & &1.id)

        %{
          state
          | tracker: tracker,
            died: MapSet.new(),
            stopped: MapSet.intersection(state.stopped, ids)
        }

      # That Docker is gone says nothing about the apps
      {:error, _reason} ->
        state
    end
  end

  defp handle({_kind, alert} = event, waits) do
    Alerts.save(alert)

    # One that was stopped or removed needs no message
    if alert.ended_at == nil or alert.works do
      Task.Supervisor.start_child(Alerts.TaskSupervisor, fn -> Alerts.deliver(event, waits) end)
    end
  end

  # Homeyard stops and replaces these itself
  defp busy(containers) do
    operations = Apps.list_operations()

    if operations == %{} do
      []
    else
      for container <- containers,
          container.compose_project,
          id = Apps.operation_id(Apps.find_by_container(container), container.compose_project),
          is_map_key(operations, id),
          do: container.id
    end
  end
end
