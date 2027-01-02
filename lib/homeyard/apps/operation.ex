defmodule Homeyard.Apps.Operation do
  @moduledoc """
  Installs, changes or uninstalls an app in the background.

  There is at most one operation for each app. Its progress is kept in the
  registry, so a page that is opened halfway can show it.
  """
  use GenServer, restart: :temporary

  require Logger

  alias Homeyard.Apps
  alias Homeyard.Apps.App

  @type progress :: %{
          optional(:bytes) => non_neg_integer(),
          action:
            :install
            | :uninstall
            | :connect
            | :move
            | :update
            | :edit
            | :port
            | :access
            | :configure
            | :backup
            | :restore
            | :start
            | :stop,
          step:
            :preparing
            | :downloading
            | :starting
            | :removing
            | :restarting
            | :stopping
            | :saving
            | :copying
            | :checking
            | :restoring,
          percent: 0..100 | nil
        }

  @doc """
  Starts running `fun`, which gets a function to report its progress with.
  """
  @spec start(App.id(), progress(), ((progress() -> any()) -> :ok | {:error, String.t()})) ::
          :ok | {:error, :busy}
  def start(id, progress, fun) do
    case DynamicSupervisor.start_child(Apps.Supervisor, {__MODULE__, {id, progress, fun}}) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> {:error, :busy}
    end
  end

  @spec list() :: %{App.id() => progress()}
  def list do
    Apps.Registry
    |> Registry.select([{{:"$1", :_, :"$2"}, [], [{{:"$1", :"$2"}}]}])
    |> Map.new()
  end

  def start_link({id, progress, _fun} = args) do
    GenServer.start_link(__MODULE__, args, name: {:via, Registry, {Apps.Registry, id, progress}})
  end

  @impl true
  def init(args), do: {:ok, args, {:continue, :run}}

  @impl true
  def handle_continue(:run, {id, progress, fun} = state) do
    Apps.broadcast({:app_progress, id, progress})

    result =
      try do
        fun.(&report(id, &1))
      rescue
        error ->
          Logger.error(Exception.format(:error, error, __STACKTRACE__))
          {:error, Exception.message(error)}
      end

    with {:error, message} <- result,
         do: Logger.error("Failed to #{progress.action} #{id}: #{message}")

    # No longer list the operation once the result was sent
    Registry.unregister(Apps.Registry, id)
    Apps.broadcast({:app_finished, id, progress.action, result})

    {:stop, :normal, state}
  end

  # Docker reports far more often than there is something new to show
  defp report(id, progress) do
    {^progress, previous} =
      Registry.update_value(Apps.Registry, id, fn _previous -> progress end)

    if progress != previous, do: Apps.broadcast({:app_progress, id, progress})
  end
end
