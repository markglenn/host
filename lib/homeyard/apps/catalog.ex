defmodule Homeyard.Apps.Catalog do
  @moduledoc """
  The apps in the store that were made for Homeyard.

  They are in [a repository of their own](https://github.com/homeyardapp/homeyard-catalog),
  so an app can be added or updated without a new version of Homeyard. GitHub makes an
  archive of it, which is downloaded when Homeyard starts for the first time, and then
  daily when it has changed. There are no apps until the first download is done.

  Each download is a folder in `.catalog`, next to the installed apps. The one before
  it is kept, as its files can still be in use. `current.json` says which one it is.
  """
  use GenServer

  require Logger

  alias Homeyard.Apps
  alias Homeyard.Apps.App

  # The layout of the repository. Raising it is only for changes that every older
  # version of Homeyard has to ignore. An app that needs a newer Homeyard can say so itself.
  @format 1

  @refresh_after :timer.hours(24)
  @retry_after :timer.hours(1)
  # There is nothing to use in the meantime
  @retry_first_after :timer.minutes(1)

  # What is unpacked is kept in memory
  @max_download 100_000_000
  @max_unpacked 200_000_000

  @current "current.json"

  @type files :: %{String.t() => binary()}

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @doc """
  Lists the apps, without those that are invalid.

  With a `catalog_dir` in the config, they are read from there each time. That is for
  working on them.
  """
  @spec list(GenServer.server()) :: [App.t()]
  def list(server \\ __MODULE__) do
    case config()[:catalog_dir] do
      dir when is_binary(dir) and server == __MODULE__ -> read(dir)
      _ -> GenServer.call(server, :list)
    end
  end

  @doc """
  Whether there are apps, or why there are none yet.
  """
  @spec status(GenServer.server()) :: :ready | :downloading | :failed
  def status(server \\ __MODULE__) do
    if is_binary(config()[:catalog_dir]) and server == __MODULE__,
      do: :ready,
      else: GenServer.call(server, :status)
  end

  @doc """
  Downloads the catalog now if it has changed, instead of once a day. Waits until
  that is done.
  """
  @spec refresh(GenServer.server()) :: {:ok, :changed | :unchanged} | {:error, any()}
  def refresh(server \\ __MODULE__) do
    if is_binary(config()[:catalog_dir]) and server == __MODULE__ do
      # It is read each time, but open pages don't know that
      Apps.broadcast(:catalog_changed)
      {:ok, :changed}
    else
      GenServer.call(server, :refresh, :infinity)
    end
  end

  @impl true
  def init(opts) do
    state = %{
      url: Keyword.get(opts, :url, config()[:catalog_url]),
      path: opts[:path] || Path.join(config()[:data_dir], ".catalog"),
      homeyard: opts[:homeyard] || App.homeyard_version(),
      etag: nil,
      folder: nil,
      apps: [],
      failed?: false,
      task: nil,
      timer: nil,
      waiting: []
    }

    state = load(state)
    {:ok, if(state.url, do: schedule(state, first_refresh(state)), else: state)}
  end

  defp load(state) do
    with {:ok, json} <- File.read(Path.join(state.path, @current)),
         {:ok, %{"folder" => folder, "homeyard" => homeyard, "etag" => etag}} <-
           Jason.decode(json),
         true <- folder == Path.basename(folder),
         [_ | _] = apps <- read(Path.join(state.path, folder)) do
      # Another version of Homeyard can use other files of it, so it is downloaded again
      etag = if homeyard == state.homeyard, do: etag
      %{state | apps: apps, folder: folder, etag: etag}
    else
      _ -> state
    end
  end

  defp first_refresh(%{etag: nil}), do: 0

  defp first_refresh(state) do
    checked = File.stat!(Path.join(state.path, @current), time: :posix).mtime
    max(@refresh_after - :timer.seconds(System.os_time(:second) - checked), 0)
  end

  @impl true
  def handle_call(:list, _from, state), do: {:reply, state.apps, state}

  def handle_call(:status, _from, state) do
    status =
      cond do
        state.folder -> :ready
        state.url == nil or (state.failed? and state.task == nil) -> :failed
        true -> :downloading
      end

    {:reply, status, state}
  end

  def handle_call(:refresh, _from, %{url: nil} = state),
    do: {:reply, {:error, "there is no address to download it from"}, state}

  def handle_call(:refresh, from, state),
    do: {:noreply, start_refresh(%{state | waiting: [from | state.waiting]})}

  @impl true
  def handle_info(:refresh, state), do: {:noreply, start_refresh(state)}

  def handle_info({ref, result}, %{task: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    refreshed(result, %{state | task: nil})
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{task: %{ref: ref}} = state),
    do: refreshed({:error, reason}, %{state | task: nil})

  # Not done in this process, as the store would have to wait for it
  defp start_refresh(%{task: nil} = state) do
    task = Task.Supervisor.async_nolink(Apps.TaskSupervisor, fn -> download_new(state) end)
    %{state | task: task}
  end

  defp start_refresh(state), do: state

  # One that was asked for replaces the next one
  defp schedule(state, time) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | timer: Process.send_after(self(), :refresh, time)}
  end

  defp answer(state, result) do
    Enum.each(state.waiting, &GenServer.reply(&1, result))
    %{state | waiting: []}
  end

  defp refreshed({:ok, changes}, state) do
    state = state |> Map.merge(changes) |> schedule(@refresh_after) |> answer({:ok, :changed})
    {:noreply, state, {:continue, :broadcast}}
  end

  defp refreshed(:unchanged, state),
    do: {:noreply, state |> schedule(@refresh_after) |> answer({:ok, :unchanged})}

  defp refreshed({:error, reason}, state) do
    Logger.warning("Failed to download the catalog: #{inspect(reason)}")
    retry = if state.folder, do: @retry_after, else: @retry_first_after
    state = %{state | failed?: true} |> schedule(retry) |> answer({:error, reason})
    # The store says that there are no apps
    if state.folder, do: {:noreply, state}, else: {:noreply, state, {:continue, :broadcast}}
  end

  @impl true
  def handle_continue(:broadcast, state) do
    Apps.broadcast(:catalog_changed)
    {:noreply, state}
  end

  defp download_new(state) do
    case download(state.url, state.etag) do
      {:ok, files, etag} ->
        save(state, files, etag)

      :unchanged ->
        File.touch!(Path.join(state.path, @current))
        :unchanged

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp save(state, files, etag) do
    folder = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    path = Path.join(state.path, folder)
    write!(files, path)

    case read(path) do
      [] ->
        File.rm_rf!(path)
        {:error, "none of its apps are valid"}

      apps ->
        current = Path.join(state.path, @current)
        json = Jason.encode!(%{folder: folder, etag: etag, homeyard: state.homeyard})
        File.write!(current <> ".new", json)
        File.rename!(current <> ".new", current)

        for old <- File.ls!(state.path) -- [@current, folder, state.folder],
            do: File.rm_rf!(Path.join(state.path, old))

        {:ok, %{apps: apps, folder: folder, etag: etag}}
    end
  end

  @doc """
  Writes the files of a download to a folder, with a folder for each app.
  """
  @spec write!(files(), Path.t()) :: :ok
  def write!(files, path) do
    for {name, content} <- files do
      file = Path.join(path, name)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, content)
    end

    :ok
  end

  @doc """
  Reads the apps in a folder.
  """
  @spec read(Path.t()) :: [App.t()]
  def read(path) do
    for app <- App.list(path), reduce: [] do
      apps ->
        if File.regular?(Path.join(app.path, "docker-compose.yml")) do
          apps ++ [app]
        else
          Logger.warning("Ignored #{app.path}: it has no docker-compose.yml")
          apps
        end
    end
  end

  @doc """
  Downloads the files of the apps, unless they are those of `etag`.
  """
  @spec download(String.t(), String.t() | nil) ::
          {:ok, files(), String.t() | nil} | :unchanged | {:error, any()}
  def download(url, etag \\ nil) do
    # A connection that is kept until the next time can be dead by then, such as after
    # the computer slept. That would only show after waiting for an answer
    headers = [{"connection", "close"}] ++ if(etag, do: [{"if-none-match", etag}], else: [])
    request = Finch.build(:get, url, headers)
    start = %{status: nil, etag: nil, body: [], size: 0}

    case Finch.stream_while(request, Homeyard.Finch, start, &receive_part/2,
           receive_timeout: 60_000
         ) do
      {:ok, %{size: size}} when size > @max_download -> {:error, "it is too large"}
      {:ok, %{status: 304}} -> :unchanged
      {:ok, %{status: 200} = answer} -> answer.body |> Enum.reverse() |> unpack(answer.etag)
      {:ok, %{status: status}} -> {:error, {:unexpected_status, status}}
      {:error, reason, _answer} -> {:error, reason}
    end
  end

  defp receive_part({:status, status}, answer), do: {:cont, %{answer | status: status}}
  defp receive_part({:trailers, _headers}, answer), do: {:cont, answer}

  defp receive_part({:headers, headers}, answer),
    do: {:cont, %{answer | etag: Enum.find_value(headers, fn {k, v} -> k == "etag" && v end)}}

  defp receive_part({:data, data}, answer) do
    answer = %{answer | body: [data | answer.body], size: answer.size + byte_size(data)}
    {if(answer.size > @max_download, do: :halt, else: :cont), answer}
  end

  defp unpack(body, etag) do
    with {:ok, tar} <- inflate(body),
         {:ok, entries} <- :erl_tar.extract({:binary, tar}, [:memory]),
         files = Map.new(entries, fn {name, content} -> {inside(name), content} end),
         :ok <- validate_format(files["catalog.yml"]) do
      {:ok, for({name, content} <- files, file = app_file(name), into: %{}, do: {file, content}),
       etag}
    end
  end

  defp inflate(body) do
    zlib = :zlib.open()

    try do
      # As gzip
      :zlib.inflateInit(zlib, 31)
      inflate(zlib, :zlib.safeInflate(zlib, body), [], 0)
    rescue
      ErlangError -> {:error, "it isn't an archive"}
    after
      :zlib.close(zlib)
    end
  end

  defp inflate(zlib, {status, output}, parts, size) do
    size = size + IO.iodata_length(output)
    parts = [parts, output]

    cond do
      size > @max_unpacked -> {:error, "it is too large"}
      status == :finished -> {:ok, IO.iodata_to_binary(parts)}
      true -> inflate(zlib, :zlib.safeInflate(zlib, []), parts, size)
    end
  end

  # Everything is in a folder with the name of the branch
  defp inside(name), do: name |> to_string() |> String.split("/", parts: 2) |> List.last()

  defp validate_format(nil), do: {:error, "it has no catalog.yml"}

  defp validate_format(text) do
    case YamlElixir.read_from_string(text) do
      {:ok, %{"format" => @format}} ->
        :ok

      {:ok, %{"format" => format}} ->
        {:error, "Homeyard is too old for format #{inspect(format)}"}

      _ ->
        {:error, "its catalog.yml is invalid"}
    end
  end

  # Nothing else is written, so a name can't lead to another folder
  defp app_file("apps/" <> file) do
    if file =~ ~r/\A[a-z0-9][a-z0-9-]*\/([\w-]+\.(yml|webp|png|jpg))\z/, do: file
  end

  defp app_file(_name), do: nil

  defp config, do: Application.fetch_env!(:homeyard, Apps)
end
