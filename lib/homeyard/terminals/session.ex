defmodule Homeyard.Terminals.Session do
  @moduledoc """
  An open shell, with its last output and the processes that watch it.

  It ends when nobody watched it for a day, or after a minute when nothing was
  typed in it.
  """
  use GenServer, restart: :temporary, shutdown: 10_000

  alias Homeyard.Docker.TtyClient
  alias Homeyard.Terminals
  alias Homeyard.Terminals.History

  @registry Homeyard.Terminals.Registry

  def start_link(%{id: id} = args),
    do: GenServer.start_link(__MODULE__, args, name: {:via, Registry, {@registry, id}})

  @impl true
  def init(args) do
    # For terminate/2 to end the shell when Homeyard is stopped
    Process.flag(:trap_exit, true)

    case TtyClient.start_link(args.container_id, args.size) do
      {:ok, tty} ->
        state = %{
          id: args.id,
          container_id: args.container_id,
          started_at: DateTime.utc_now(),
          tty: tty,
          size: args.size,
          viewers: %{},
          history: struct!(History, Keyword.take(config(), [:max])),
          used: false,
          place: args.place,
          expiry: nil
        }

        # Its output only arrives after this
        {:ok, add_viewer(state, args.viewer, args.size)}

      {:error, message} ->
        {:stop, {:shutdown, {:message, message}}}
    end
  end

  @impl true
  def handle_call({:attach, viewer, container_id, size}, _from, state) do
    if container_id == state.container_id do
      state = add_viewer(state, viewer, size)
      # Lets it draw everything again, as the start of that may be gone
      if History.full_screen?(state.history) and size in [nil, state.size], do: redraw(state)
      {:reply, :ok, put_size(state, size)}
    else
      {:reply, {:error, "This terminal is of another container"}, state}
    end
  end

  @impl true
  def handle_cast({:write, viewer, data}, state) do
    TtyClient.write(state.tty, data)
    state = if state.used, do: state, else: put_info(%{state | used: true})
    {:noreply, put_size(state, state.viewers[viewer])}
  end

  def handle_cast({:resize, viewer, size}, state) do
    if is_map_key(state.viewers, viewer),
      do: {:noreply, put_size(put_in(state.viewers[viewer], size), size)},
      else: {:noreply, state}
  end

  def handle_cast({:place, place}, state), do: {:noreply, put_info(%{state | place: place})}
  def handle_cast(:stop, state), do: close(state)

  @impl true
  def handle_info({:terminal_read, data} = message, state) do
    for {viewer, _size} <- state.viewers, do: send(viewer, message)
    {:noreply, update_in(state.history, &History.add(&1, data))}
  end

  def handle_info(:terminal_closed, state), do: close(state)
  def handle_info({:EXIT, tty, _reason}, %{tty: tty} = state), do: close(state)

  def handle_info({:DOWN, _ref, :process, viewer, _reason}, state) do
    state = update_in(state.viewers, &Map.delete(&1, viewer))
    state = if state.viewers == %{}, do: expire_later(state), else: state
    {:noreply, put_info(state)}
  end

  def handle_info({:expire, ref}, %{expiry: ref} = state), do: close(state)
  def handle_info(:restore_size, state), do: {:noreply, resize(state)}
  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    # This ends the shell, unless it already did
    GenServer.stop(state.tty, :shutdown, 8_000)
  catch
    :exit, _reason -> :ok
  end

  defp close(state) do
    # First, so a new one can have this id
    Registry.unregister(@registry, state.id)
    for {viewer, _size} <- state.viewers, do: send(viewer, :terminal_closed)
    Terminals.broadcast_change()
    {:stop, :normal, state}
  end

  defp add_viewer(state, viewer, size) do
    Process.monitor(viewer)
    send(viewer, {:terminal_replay, History.replay(state.history)})
    put_info(%{state | viewers: Map.put(state.viewers, viewer, size), expiry: nil})
  end

  defp put_info(state) do
    info = %{
      id: state.id,
      container_id: state.container_id,
      started_at: state.started_at,
      viewers: map_size(state.viewers),
      used: state.used,
      place: state.place
    }

    Registry.update_value(@registry, state.id, fn _previous -> info end)
    Terminals.broadcast_change()
    state
  end

  defp expire_later(state) do
    ref = make_ref()

    after_ms =
      if state.used,
        do: config()[:forgotten_after] || :timer.hours(24),
        else: config()[:unused_after] || :timer.minutes(1)

    Process.send_after(self(), {:expire, ref}, after_ms)
    %{state | expiry: ref}
  end

  defp put_size(state, size) when size in [nil, state.size], do: state
  defp put_size(state, size), do: resize(%{state | size: size})

  defp resize(%{size: nil} = state), do: state

  defp resize(state) do
    TtyClient.resize(state.tty, state.size)
    state
  end

  # Programs only draw everything again when the size changes
  defp redraw(%{size: {cols, rows}} = state) when rows > 1 do
    TtyClient.resize(state.tty, {cols, rows - 1})
    Process.send_after(self(), :restore_size, 100)
  end

  defp redraw(_state), do: :ok

  defp config, do: Application.get_env(:homeyard, Homeyard.Terminals, [])
end
