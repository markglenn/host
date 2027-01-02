defmodule Homeyard.Alerts.Tracker do
  @moduledoc """
  Decides which problems of containers are worth a message.

  It gets the containers every now and then, and remembers what it needs in between.
  A container is followed by its Compose service, as an update replaces it.

    * One that Docker restarts has to keep crashing, as once can happen
    * One that was stopped on purpose isn't a problem, whatever its exit code is
    * It only works again when it has for a while, so a problem that comes and goes is
      one alert
  """

  alias Homeyard.Alerts.Alert
  alias Homeyard.Containers.Container

  # How long a problem has to last, in seconds
  @lasts %{crashing: 20, failed: 5, unhealthy: 0}
  # How long it has to be gone
  @gone 60

  defstruct open: %{}, seen: %{}, fine: %{}, old: MapSet.new(), first?: true

  @type key :: String.t()
  @type t :: %__MODULE__{
          # The alerts that were sent, and didn't end
          open: %{key() => Alert.t()},
          # Since when there is a problem, and since when it seems to be gone
          seen: %{key() => DateTime.t()},
          fine: %{key() => DateTime.t()},
          # Containers that had already failed when Homeyard started
          old: MapSet.t(Container.id()),
          first?: boolean()
        }

  @type event :: {:started, Alert.t()} | {:ended, Alert.t()}

  @spec new([Alert.t()]) :: t()
  def new(open) do
    %__MODULE__{
      open: Map.new(open, &{&1.key, &1}),
      seen: Map.new(open, &{&1.key, &1.started_at})
    }
  end

  @doc """
  Compares the containers with what is known.

  Options, with ids of containers:

    * `:died` - those that stopped by themselves since the last time. Docker may have
      restarted them already
    * `:stopped` - those that were stopped on purpose
    * `:busy` - those that Homeyard is changing, which are left alone
  """
  @spec update(t(), [Container.t()], DateTime.t(), keyword()) :: {t(), [event()]}
  def update(tracker, containers, now, opts \\ []) do
    ids = Map.new([:died, :stopped, :busy], &{&1, MapSet.new(opts[&1] || [])})
    there = MapSet.new(containers, &key/1)

    {tracker, events} =
      containers
      |> Enum.reject(&(&1.id in ids.busy))
      |> Enum.reduce({tracker, []}, fn container, {tracker, events} ->
        {tracker, event} = check(tracker, container, problem(container, ids), now)
        {tracker, event ++ events}
      end)

    missing = Enum.reject(Map.keys(tracker.seen), &(&1 in there))

    {tracker, events} =
      Enum.reduce(missing, {tracker, events}, fn key, {tracker, events} ->
        {tracker, event} = seems_fine(tracker, key, now, false)
        {tracker, event ++ events}
      end)

    {%{tracker | first?: false}, Enum.reverse(events)}
  end

  @spec key(Container.t()) :: key()
  def key(container) do
    case Container.compose_service(container) do
      {project, service, number} -> Enum.join([project, service, number], "/")
      nil -> container.name
    end
  end

  defp problem(container, ids) do
    case {Container.problem(container), Container.state(container)} do
      {:failed, _} -> if container.id not in ids.stopped, do: :failed
      {nil, :running} -> if container.id in ids.died, do: :crashing
      {problem, _} -> problem
    end
  end

  defp check(tracker, container, nil, now) do
    key = key(container)
    tracker = %{tracker | old: MapSet.delete(tracker.old, container.id)}

    cond do
      not is_map_key(tracker.seen, key) -> {tracker, []}
      Container.state(container) != :running -> ended(tracker, key, now, false)
      # It isn't known yet whether it works
      Container.status_text(container) =~ "(health: starting)" -> {tracker, []}
      true -> seems_fine(tracker, key, now, true)
    end
  end

  defp check(tracker, container, problem, now) do
    key = key(container)

    tracker = %{
      tracker
      | seen: Map.put_new(tracker.seen, key, now),
        fine: Map.delete(tracker.fine, key)
    }

    cond do
      is_map_key(tracker.open, key) ->
        {tracker, []}

      # There is no need to wake someone up for what failed days ago
      problem == :failed and (tracker.first? or container.id in tracker.old) ->
        {%{
           tracker
           | old: MapSet.put(tracker.old, container.id),
             seen: Map.delete(tracker.seen, key)
         }, []}

      DateTime.diff(now, tracker.seen[key]) >= @lasts[problem] ->
        alert = %Alert{
          id: Ecto.UUID.generate(),
          key: key,
          container_id: container.id,
          name: container.name,
          problem: problem,
          exit_code: if(problem != :unhealthy, do: Container.last_exit_code(container)),
          started_at: now
        }

        {%{tracker | open: Map.put(tracker.open, key, alert)}, [{:started, alert}]}

      true ->
        {tracker, []}
    end
  end

  defp seems_fine(tracker, key, now, works?) do
    tracker = %{tracker | fine: Map.put_new(tracker.fine, key, now)}

    if DateTime.diff(now, tracker.fine[key]) >= @gone,
      do: ended(tracker, key, now, works?),
      else: {tracker, []}
  end

  defp ended(tracker, key, now, works?) do
    {alert, open} = Map.pop(tracker.open, key)
    # It already worked when that wasn't sure yet
    ended_at = if works?, do: tracker.fine[key], else: now

    tracker = %{
      tracker
      | open: open,
        seen: Map.delete(tracker.seen, key),
        fine: Map.delete(tracker.fine, key)
    }

    {tracker, if(alert, do: [{:ended, %{alert | ended_at: ended_at, works: works?}}], else: [])}
  end
end
