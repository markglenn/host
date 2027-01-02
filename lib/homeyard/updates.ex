defmodule Homeyard.Updates do
  @moduledoc """
  Looks for a newer release of Homeyard itself, once a day.

  Updating is left to the user, as Homeyard can't replace itself while it runs.
  """
  use GenServer

  require Logger

  alias Homeyard.Apps.App

  @releases "https://github.com/homeyardapp/homeyard/releases"

  @check_every :timer.hours(24)
  @retry_after :timer.hours(1)

  @type release :: %{version: String.t(), url: String.t()}

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @doc """
  The newest release, if this is an older one.
  """
  @spec available(GenServer.server()) :: release() | nil
  def available(server \\ __MODULE__) do
    GenServer.call(server, :available)
  catch
    # Every page asks for it, and also works without
    :exit, _reason -> nil
  end

  @doc """
  Looks for a newer release now, and waits until that is done.
  """
  @spec check(GenServer.server()) :: :ok | {:error, any()}
  def check(server \\ __MODULE__) do
    GenServer.call(server, :check, :infinity)
  catch
    :exit, reason -> {:error, reason}
  end

  @impl true
  def init(opts) do
    state = %{
      url: opts[:url],
      version: opts[:version] || App.homeyard_version(),
      available: nil,
      task: nil,
      timer: nil,
      waiting: []
    }

    if url(state), do: send(self(), :check)
    {:ok, state}
  end

  @impl true
  def handle_call(:available, _from, state), do: {:reply, state.available, state}

  def handle_call(:check, from, state) do
    if url(state),
      do: {:noreply, start_check(%{state | waiting: [from | state.waiting]})},
      else: {:reply, {:error, "there is no address to ask"}, state}
  end

  @impl true
  def handle_info(:check, state), do: {:noreply, start_check(state)}

  def handle_info({ref, result}, %{task: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, checked(result, %{state | task: nil})}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{task: %{ref: ref}} = state),
    do: {:noreply, checked({:error, reason}, %{state | task: nil})}

  # Not done in this process, as pages would have to wait for it
  defp start_check(%{task: nil} = state) do
    url = url(state)
    task = Task.Supervisor.async_nolink(Homeyard.Apps.TaskSupervisor, fn -> latest(url) end)
    %{state | task: task}
  end

  defp start_check(state), do: state

  defp checked({:ok, version}, state) do
    newer? = version != nil and Version.compare(version, state.version) == :gt
    release = if newer?, do: %{version: version, url: "#{@releases}/tag/v#{version}"}
    %{state | available: release} |> schedule(@check_every) |> reply(:ok)
  end

  defp checked({:error, reason}, state) do
    Logger.warning("Failed to look for a newer Homeyard: #{inspect(reason)}")
    state |> schedule(@retry_after) |> reply({:error, reason})
  end

  defp schedule(state, time) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | timer: Process.send_after(self(), :check, time)}
  end

  defp reply(state, result) do
    for from <- state.waiting, do: GenServer.reply(from, result)
    %{state | waiting: []}
  end

  # The version of the latest release, or `nil` when there is none
  defp latest(url) do
    # A connection that is kept can be dead by the next time
    headers = [
      {"accept", "application/vnd.github+json"},
      {"user-agent", "homeyard"},
      {"connection", "close"}
    ]

    request = Finch.build(:get, url, headers)

    case Finch.request(request, Homeyard.Finch, receive_timeout: 30_000) do
      {:ok, %{status: 200, body: body}} -> parse(body)
      {:ok, %{status: 404}} -> {:ok, nil}
      {:ok, %{status: status}} -> {:error, {:unexpected_status, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp parse(body) do
    with {:ok, %{"tag_name" => "v" <> version}} <- Jason.decode(body),
         {:ok, %Version{pre: pre}} <- Version.parse(version) do
      # One to try out isn't for everyone
      {:ok, if(pre == [], do: version)}
    else
      _ -> {:error, "the answer has no version"}
    end
  end

  defp url(state), do: state.url || Application.get_env(:homeyard, __MODULE__, [])[:url]
end
