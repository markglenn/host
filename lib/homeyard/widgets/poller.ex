defmodule Homeyard.Widgets.Poller do
  @moduledoc """
  Keeps the data of the widgets up to date, while a page shows them.

  The data is fetched once for all pages. When fetching fails, the data from
  before is kept next to the error.
  """
  use GenServer

  alias Homeyard.Widgets
  alias Homeyard.Widgets.Request
  alias Phoenix.PubSub

  @topic "widgets"

  # Of a graph that Homeyard remembers
  @max_points 60

  @type view :: %{
          id: String.t(),
          title: String.t(),
          size: :small | :wide,
          shown: Request.shown() | nil,
          error: String.t() | nil
        }
  @type views :: %{String.t() => view()}

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Keeps the data up to date until the calling process stops, which gets
  `{:widgets_changed, views}`.
  """
  @spec watch() :: views()
  def watch do
    :ok = PubSub.subscribe(Homeyard.PubSub, @topic)
    GenServer.call(__MODULE__, :watch)
  end

  @doc """
  What the widgets show now.
  """
  @spec views() :: views()
  def views, do: GenServer.call(__MODULE__, {:reload, %{}})

  @doc """
  Reads the widgets again, after they were changed. Takes results that are
  known already, by widget.
  """
  @spec reload(%{String.t() => {:ok, Request.shown()} | {:error, String.t()}}) :: views()
  def reload(results \\ %{}), do: GenServer.call(__MODULE__, {:reload, results})

  @impl true
  def init(_arg), do: {:ok, %{watchers: MapSet.new(), widgets: %{}}}

  @impl true
  def handle_call(:watch, {pid, _}, state) do
    state = %{state | watchers: MapSet.put(state.watchers, Process.monitor(pid))}
    state = state |> load(%{}) |> plan()
    {:reply, views(state), state}
  end

  def handle_call({:reload, results}, _from, state) do
    before = views(state)
    state = state |> load(results) |> plan()
    views = views(state)
    if views != before, do: broadcast(views)
    {:reply, views, state}
  end

  @impl true
  def handle_info({:due, id, timer}, state) do
    case state.widgets do
      %{^id => %{timer: {^timer, _}} = widget} ->
        {:noreply, put(state, fetch(%{widget | timer: nil}, state))}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({ref, result}, state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(state, ref, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    if MapSet.member?(state.watchers, ref),
      do: {:noreply, %{state | watchers: MapSet.delete(state.watchers, ref)}},
      else: {:noreply, finish(state, ref, {:error, "Something went wrong"})}
  end

  defp finish(state, ref, result) do
    case Enum.find(state.widgets, fn {_, widget} -> widget.task && widget.task.ref == ref end) do
      {_id, widget} ->
        state = state |> put(result(%{widget | task: nil}, result)) |> plan()
        broadcast(views(state))
        state

      # Of a widget that was changed or deleted in the meantime
      nil ->
        state
    end
  end

  # A widget that has other settings now starts over
  defp load(state, results) do
    widgets =
      Map.new(Widgets.list(), fn instance ->
        definition = Widgets.definition(instance.kind)

        widget =
          case state.widgets[instance.id] do
            %{instance: old, definition: ^definition} = widget
            when old.settings == instance.settings and old.origin == instance.origin ->
              %{widget | instance: instance}

            old ->
              stop(old)

              %{
                instance: instance,
                definition: definition,
                shown: nil,
                error: nil,
                at: nil,
                points: [],
                timer: nil,
                task: nil
              }
          end

        {instance.id,
         if(result = results[instance.id], do: widget |> stop() |> result(result), else: widget)}
      end)

    for {id, widget} <- state.widgets, not is_map_key(widgets, id), do: stop(widget)
    %{state | widgets: widgets}
  end

  defp stop(nil), do: nil

  defp stop(widget) do
    with {_, timer} <- widget.timer, do: Process.cancel_timer(timer)
    if widget.task, do: Task.shutdown(widget.task, :brutal_kill)
    %{widget | timer: nil, task: nil}
  end

  defp result(widget, {:ok, shown}),
    do: remember(%{widget | shown: shown, error: nil, at: now()})

  defp result(widget, {:error, error}), do: %{widget | error: error, at: now()}

  # The points of a graph have the same distance, so it starts over after a pause
  defp remember(%{shown: %{type: :graph, history: nil, number: number}} = widget) do
    pause = 3 * widget.definition.every * 1000

    points =
      case widget.points do
        [{at, _} | _] = points when widget.at - at < pause -> points
        _ -> []
      end

    points = Enum.take([{widget.at, number} | points], @max_points)
    history = points |> Enum.map(&elem(&1, 1)) |> Enum.reverse()
    %{widget | points: points, shown: %{widget.shown | history: history}}
  end

  defp remember(widget), do: widget

  # Nothing is fetched when nobody sees it
  defp plan(state) do
    if MapSet.size(state.watchers) == 0 do
      state
    else
      for {_id, %{timer: nil, task: nil, definition: definition} = widget} <- state.widgets,
          definition != nil,
          reduce: state do
        state ->
          wait = if widget.at, do: max(widget.at + definition.every * 1000 - now(), 0), else: 0

          if wait == 0,
            do: put(state, fetch(widget, state)),
            else: put(state, wait(widget, wait))
      end
    end
  end

  defp wait(widget, time) do
    ref = make_ref()
    timer = Process.send_after(self(), {:due, widget.instance.id, ref}, time)
    %{widget | timer: {ref, timer}}
  end

  defp fetch(widget, state) do
    if MapSet.size(state.watchers) == 0 do
      widget
    else
      %{definition: definition, instance: instance} = widget

      task =
        Task.Supervisor.async_nolink(Homeyard.Widgets.TaskSupervisor, fn ->
          Request.run(definition, instance.settings, instance.origin)
        end)

      %{widget | task: task}
    end
  end

  defp put(state, widget), do: put_in(state.widgets[widget.instance.id], widget)

  defp views(state) do
    Map.new(state.widgets, fn {id, widget} ->
      {id,
       %{
         id: id,
         title: widget.instance.title,
         size: if(widget.definition, do: widget.definition.size, else: :wide),
         shown: widget.shown,
         error: if(widget.definition, do: widget.error, else: "This kind of widget is gone")
       }}
    end)
  end

  defp broadcast(views), do: PubSub.broadcast(Homeyard.PubSub, @topic, {:widgets_changed, views})
  defp now, do: System.monotonic_time(:millisecond)
end
