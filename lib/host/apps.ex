defmodule Host.Apps do
  @moduledoc """
  The app store: a catalog of apps, and installing them with Docker Compose.

  Installing copies the app's folder from the catalog to the data folder, with
  its variables in `.env`. The manifest is copied once the app has started, so a
  folder with a manifest is an installed app. There is no other record of it.

  Apps keep their data in Docker volumes. Those outlive the app's folder, and
  can be kept when uninstalling.
  """

  require Logger

  alias Host.Apps.App
  alias Host.Apps.Compose
  alias Host.Apps.LinuxServer
  alias Host.Apps.Operation
  alias Phoenix.PubSub

  @topic "apps"

  def subscribe, do: PubSub.subscribe(Host.PubSub, @topic)

  @doc false
  def broadcast(message), do: PubSub.broadcast(Host.PubSub, @topic, message)

  @doc """
  Lists the apps that can be installed: those in the catalog folder, and those
  of LinuxServer.io that it doesn't have. Invalid ones are logged and left out.
  """
  @spec list_catalog() :: [App.t()]
  def list_catalog do
    apps = read_apps(config(:catalog_dir))
    ids = MapSet.new(apps, & &1.id)

    sort(apps ++ Enum.reject(LinuxServer.list(), &(&1.id in ids)))
  end

  @doc """
  Lists the installed apps, in the version that is installed.
  """
  @spec list_installed() :: [App.t()]
  def list_installed, do: read_apps(config(:data_dir))

  @doc """
  The apps being installed or uninstalled, with their progress.
  """
  @spec list_operations() :: %{App.id() => Operation.progress()}
  defdelegate list_operations, to: Operation, as: :list

  @doc """
  The name of the app's Compose project, prefixed to stay clear of others.
  """
  @spec project(App.id()) :: String.t()
  def project(id), do: "host-" <> id

  @doc """
  The username and password an installed app was set up with, if it has any.
  """
  @spec login(App.t()) :: %{username: String.t(), password: String.t()} | nil
  def login(%App{login: nil}), do: nil

  def login(%App{login: login} = app) do
    variables = read_variables(app.id)

    Map.new(login, fn {key, text} ->
      text = text || ""
      {key, Regex.replace(~r/\$\{(\w+)\}/, text, fn _, name -> variables[name] || "" end)}
    end)
  end

  @doc """
  Installs an app from the catalog in the background.
  """
  @spec install(App.id()) :: :ok | {:error, :busy | :not_found | :already_installed}
  def install(id) do
    cond do
      find(list_installed(), id) -> {:error, :already_installed}
      app = find(list_catalog(), id) -> start_install(app)
      true -> {:error, :not_found}
    end
  end

  defp start_install(app) do
    progress = %{action: :install, step: :preparing, percent: nil}
    Operation.start(app.id, progress, &run_install(app, progress, &1))
  end

  @doc """
  Uninstalls an app in the background. Its data is kept, unless `delete_data`
  is set.
  """
  @spec uninstall(App.id(), keyword()) :: :ok | {:error, :busy | :not_found}
  def uninstall(id, opts \\ []) do
    if find(list_installed(), id) do
      progress = %{action: :uninstall, step: :removing, percent: nil}
      delete_data? = Keyword.get(opts, :delete_data, false)
      Operation.start(id, progress, fn _report -> run_uninstall(id, delete_data?) end)
    else
      {:error, :not_found}
    end
  end

  defp run_install(app, progress, report) do
    path = app_dir(app.id)

    # What is left of an install that was interrupted
    File.rm_rf!(path)
    File.mkdir_p!(path)

    # Apps can be installed at the same time, and must not pick the same port
    variables =
      :global.trans({__MODULE__, self()}, fn ->
        variables = variables(app)
        write_private!(Path.join(path, ".env"), encode_variables(variables))
        variables
      end)

    App.write_compose!(app, path)

    downloading = %{progress | step: :downloading, percent: 0}
    report.(downloading)

    with :ok <- pull(app.id, variables, &report.(%{downloading | percent: &1})),
         :ok = report.(%{progress | step: :starting}),
         :ok <- compose(app.id, variables, ["up", "--detach", "--remove-orphans"]) do
      App.write_manifest!(app, path)
    else
      {:error, message} ->
        # Volumes are left alone, they can be from an earlier install
        compose(app.id, variables, ["down", "--remove-orphans"])
        File.rm_rf!(path)
        {:error, message}
    end
  end

  defp run_uninstall(id, delete_data?) do
    args = ["down", "--remove-orphans"] ++ if(delete_data?, do: ["--volumes"], else: [])

    with :ok <- compose(id, read_variables(id), args) do
      File.rm_rf!(app_dir(id))
      :ok
    end
  end

  # The layers are all known early on, but their sizes only once they start
  # downloading. So every layer counts the same.
  defp pull(id, variables, report) do
    layers = :ets.new(:layers, [:private])
    highest = :counters.new(1, [])

    try do
      compose(id, variables, ["pull"], fn
        %{"parent_id" => parent, "id" => layer} = event ->
          percent = if event["status"] == "Done", do: 100, else: event["percent"] || 0
          :ets.insert(layers, {{parent, layer}, percent})
          percents = for {_layer, percent} <- :ets.tab2list(layers), do: percent
          percent = div(Enum.sum(percents), length(percents))

          # A layer that shows up late would otherwise move the progress back
          report.(
            :counters.get(highest, 1)
            |> max(percent)
            |> tap(&:counters.put(highest, 1, &1))
          )

        _event ->
          :ok
      end)
    after
      :ets.delete(layers)
    end
  end

  defp compose(id, variables, args, fun \\ fn _event -> :ok end),
    do: Compose.run(app_dir(id), project(id), variables, args, fun)

  # The secrets are derived, so they still fit data that was kept earlier
  defp variables(app) do
    %{
      "APP_BIND" => config(:bind),
      "APP_PORT" => to_string(free_port(app.port)),
      "APP_TIMEZONE" => timezone(),
      "APP_PASSWORD" => app.id |> secret("password") |> binary_part(0, 24),
      "APP_SECRET" => secret(app.id, "secret")
    }
  end

  defp timezone do
    with {:ok, path} <- File.read_link("/etc/localtime"),
         [_, zone] <- Regex.run(~r{zoneinfo/([\w+/-]+)\z}, path) do
      zone
    else
      _ -> "Etc/UTC"
    end
  end

  defp encode_variables(variables),
    do: Enum.map(variables, fn {name, value} -> [name, "=", value, "\n"] end)

  defp read_variables(id) do
    case File.read(Path.join(app_dir(id), ".env")) do
      {:ok, text} ->
        for line <- String.split(text, "\n", trim: true),
            [name, value] <- [String.split(line, "=", parts: 2)],
            into: %{},
            do: {name, value}

      {:error, _reason} ->
        %{}
    end
  end

  # A port is also taken by an app that is stopped or still being installed
  defp free_port(preferred) do
    taken =
      for path <- Path.wildcard(Path.join(config(:data_dir), "*/.env"), match_dot: true),
          do: read_variables(path |> Path.dirname() |> Path.basename())["APP_PORT"]

    Enum.find(preferred..65_535, preferred, fn port ->
      to_string(port) not in taken and available?(port)
    end)
  end

  defp available?(port) do
    {:ok, ip} = config(:bind) |> to_charlist() |> :inet.parse_address()

    case :gen_tcp.listen(port, ip: ip, reuseaddr: true) do
      {:ok, socket} -> :gen_tcp.close(socket) == :ok
      {:error, _reason} -> false
    end
  end

  defp secret(id, purpose) do
    :hmac
    |> :crypto.mac(:sha256, seed(), "#{id}:#{purpose}")
    |> Base.encode16(case: :lower)
  end

  defp seed do
    path = Path.join(config(:data_dir), ".seed")

    case File.read(path) do
      {:ok, seed} ->
        seed

      {:error, :enoent} ->
        write_private!(path, Base.encode16(:crypto.strong_rand_bytes(32)))
        File.read!(path)
    end
  end

  # Restricts access before there is anything to read
  defp write_private!(path, content) do
    File.touch!(path)
    File.chmod!(path, 0o600)
    File.write!(path, content)
  end

  defp read_apps(dir) do
    [dir, "*", App.manifest()]
    |> Path.join()
    |> Path.wildcard()
    |> Enum.flat_map(fn manifest ->
      case App.read(Path.dirname(manifest)) do
        {:ok, app} ->
          [app]

        {:error, reason} ->
          Logger.warning("Ignored #{manifest}: #{reason}")
          []
      end
    end)
    |> sort()
  end

  defp sort(apps), do: Enum.sort_by(apps, &String.downcase(&1.name))

  defp find(apps, id), do: Enum.find(apps, &(&1.id == id))

  defp app_dir(id), do: Path.join(config(:data_dir), id)

  defp config(:catalog_dir) do
    Application.fetch_env!(:host, __MODULE__)[:catalog_dir] ||
      Application.app_dir(:host, "priv/catalog")
  end

  defp config(key), do: :host |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(key)
end
