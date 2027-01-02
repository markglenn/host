defmodule Homeyard.Terminals do
  @moduledoc """
  The shells that are open in containers.

  They belong to Homeyard and not to a browser, so they keep running when a page is
  reloaded or loses its connection. Any number of them can watch one. They don't
  survive a restart of Homeyard or of their container.
  """

  alias Homeyard.Containers.Container
  alias Homeyard.Terminals.Session
  alias Phoenix.PubSub

  @topic "terminals"
  @max_sessions 30
  @ended "The shell has ended"

  # Starting one waits for Docker
  @timeout :timer.seconds(20)

  @type id :: String.t()
  @type size :: {cols :: pos_integer(), rows :: pos_integer()} | nil
  @type info :: %{
          id: id(),
          container_id: Container.id(),
          started_at: DateTime.t(),
          viewers: non_neg_integer(),
          used: boolean(),
          place: place()
        }

  @typedoc """
  Where the terminal window shows a shell. Those with the same tab share it, next to
  each other in a `:row` or below each other in a `:column`.
  """
  @type place :: %{tab: String.t(), direction: :row | :column}

  def child_spec(_opts) do
    children = [
      {Registry, keys: :unique, name: Homeyard.Terminals.Registry},
      {DynamicSupervisor, name: Homeyard.Terminals.Supervisor, max_children: @max_sessions}
    ]

    %{
      id: __MODULE__,
      type: :supervisor,
      start: {Supervisor, :start_link, [children, [strategy: :one_for_all]]}
    }
  end

  @doc """
  Sends `:terminals_changed` when a shell is started or ends, or when the number
  of browsers that watch it changes.
  """
  def subscribe, do: PubSub.subscribe(Homeyard.PubSub, @topic)

  @doc false
  def broadcast_change, do: PubSub.broadcast(Homeyard.PubSub, @topic, :terminals_changed)

  @spec list() :: [info()]
  def list do
    Homeyard.Terminals.Registry
    |> Registry.select([{{:_, :_, :"$1"}, [{:"/=", :"$1", nil}], [:"$1"]}])
    |> Enum.sort_by(& &1.started_at, DateTime)
  end

  @doc """
  A place in a tab of its own, after the existing ones, as tabs are sorted by this.
  """
  @spec new_place() :: place()
  def new_place do
    time = System.os_time(:nanosecond) |> to_string() |> String.pad_leading(21, "0")
    random = Base.encode16(:crypto.strong_rand_bytes(3), case: :lower)
    %{tab: "#{time}-#{random}", direction: :row}
  end

  @doc """
  Lets the caller watch a shell, which is started when there is none with this id.
  With `resume: true` it has to be there already. A new one gets the given `place`,
  or a tab of its own.

  The caller receives `{:terminal_replay, data}` with what was shown before, then
  `{:terminal_read, data}` for new output, and `:terminal_closed` at the end. It
  leaves by exiting.
  """
  @spec open(id(), Container.id(), size(), keyword()) :: {:ok, pid()} | {:error, String.t()}
  def open(id, container_id, size, opts \\ []) do
    case Registry.lookup(Homeyard.Terminals.Registry, id) do
      [{pid, _info}] -> attach(pid, container_id, size)
      [] -> if opts[:resume], do: {:error, @ended}, else: start(id, container_id, size, opts)
    end
  end

  defp attach(pid, container_id, size) do
    case GenServer.call(pid, {:attach, self(), container_id, size}, @timeout) do
      :ok -> {:ok, pid}
      {:error, message} -> {:error, message}
    end
  catch
    :exit, _reason -> {:error, @ended}
  end

  defp start(id, container_id, size, opts) do
    args = %{
      id: id,
      container_id: container_id,
      size: size,
      viewer: self(),
      place: opts[:place] || new_place()
    }

    case DynamicSupervisor.start_child(Homeyard.Terminals.Supervisor, {Session, args}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> attach(pid, container_id, size)
      {:error, {:shutdown, {:message, message}}} -> {:error, message}
      {:error, :max_children} -> {:error, "There are too many open terminals. End one first"}
    end
  end

  @spec write(pid(), binary()) :: :ok
  def write(pid, data), do: GenServer.cast(pid, {:write, self(), data})

  @doc """
  Tells the size of the caller. The shell has that of the browser that was used last.
  """
  @spec resize(pid(), size()) :: :ok
  def resize(pid, size), do: GenServer.cast(pid, {:resize, self(), size})

  @doc """
  Moves a shell to another place in the terminal window.
  """
  @spec place(id(), place()) :: :ok
  def place(id, place), do: cast(id, {:place, place})

  @doc """
  Ends a shell and what runs in it.
  """
  @spec stop(id()) :: :ok
  def stop(id), do: cast(id, :stop)

  defp cast(id, message) do
    with [{pid, _info}] <- Registry.lookup(Homeyard.Terminals.Registry, id),
         do: GenServer.cast(pid, message)

    :ok
  end
end
