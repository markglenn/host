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
  alias Host.Apps.Mounts
  alias Host.Apps.Operation
  alias Host.Containers
  alias Host.Containers.Container
  alias Host.Folders
  alias Host.Machine
  alias Host.Settings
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
  Installs an app from the catalog in the background, with folders of this
  machine connected to it.
  """
  @spec install(App.id(), Mounts.t()) ::
          :ok | {:error, :busy | :not_found | :already_installed | String.t()}
  def install(id, mounts \\ %{}) do
    cond do
      find(list_installed(), id) -> {:error, :already_installed}
      app = find(list_catalog(), id) -> start_install(app, mounts)
      true -> {:error, :not_found}
    end
  end

  defp start_install(app, mounts) do
    with {:ok, mounts} <- validate_mounts(app, mounts) do
      progress = %{action: :install, step: :preparing, percent: nil}
      Operation.start(app.id, progress, &run_install(app, mounts, progress, &1))
    end
  end

  @doc """
  The folders of this machine that are connected to an installed app.
  """
  @spec connected_folders(App.t()) :: Mounts.t()
  def connected_folders(app) do
    case File.read(compose_path(app.id)) do
      {:ok, compose} -> Mounts.connected(compose)
      {:error, _reason} -> %{}
    end
  end

  @doc """
  Changes the connected folders of an installed app, which restarts it.
  """
  @spec connect_folders(App.id(), Mounts.t()) :: :ok | {:error, :busy | :not_found | String.t()}
  def connect_folders(id, mounts) do
    with %App{} = app <- find(list_installed(), id) || {:error, :not_found},
         {:ok, mounts} <- validate_mounts(app, mounts) do
      progress = %{action: :connect, step: :restarting, percent: nil}
      Operation.start(id, progress, fn _report -> run_connect(app, mounts) end)
    end
  end

  @doc """
  The installed apps that have another version in the catalog, and whether they
  can be updated to it.
  """
  @spec list_updates() :: %{App.id() => {:available | :blocked, App.t()}}
  def list_updates do
    catalog = Map.new(list_catalog(), &{&1.id, &1})

    for installed <- list_installed(),
        update = App.update(installed, catalog[installed.id]),
        into: %{},
        do: {installed.id, {update, catalog[installed.id]}}
  end

  @doc """
  Updates an installed app to the version in the catalog, in the background.
  """
  @spec update(App.id()) :: :ok | {:error, :busy | :not_found | String.t()}
  def update(id) do
    case list_updates()[id] do
      {:available, app} ->
        installed = find(list_installed(), id)
        progress = %{action: :update, step: :downloading, percent: 0}
        Operation.start(id, progress, &run_update(installed, app, progress, &1))

      {:blocked, app} ->
        {:error, "#{app.name} can't skip a major version"}

      nil ->
        {:error, :not_found}
    end
  end

  defp validate_mounts(app, mounts) do
    targets = Enum.map(app.folders, &Mounts.target/1)

    Enum.reduce_while(mounts, {:ok, %{}}, fn {target, path}, {:ok, valid} ->
      with true <- target in targets || {:error, "#{app.name} has no folder #{target}"},
           {:ok, real} <- Folders.validate(path) do
        {:cont, {:ok, Map.put(valid, target, real)}}
      else
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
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

  @doc """
  The address that apps can be opened on, and so who can: `127.0.0.1` for only
  this machine, and `0.0.0.0` for every device that can reach it.
  """
  @spec access() :: String.t()
  def access, do: Settings.get("apps_access") || config(:bind)

  @doc """
  The addresses to choose from. That has the configured one, which can be another.
  """
  @spec access_options() :: [String.t()]
  def access_options, do: Enum.uniq(["127.0.0.1", "0.0.0.0", config(:bind)])

  @doc """
  Changes the address for apps. Installed apps keep theirs until `apply_access/1`.
  """
  @spec put_access(String.t()) :: :ok | {:error, :not_found}
  def put_access(address) do
    if address in access_options(),
      do: Settings.put("apps_access", address),
      else: {:error, :not_found}
  end

  @doc """
  The installed apps that can still be opened on another address.
  """
  @spec list_other_access() :: [App.t()]
  def list_other_access do
    access = access()
    Enum.filter(list_installed(), &(read_variables(&1.id)["APP_BIND"] != access))
  end

  @doc """
  Gives an installed app the current address in the background, which restarts it.
  """
  @spec apply_access(App.id()) :: :ok | {:error, :busy | :not_found}
  def apply_access(id) do
    if find(list_installed(), id) do
      progress = %{action: :access, step: :restarting, percent: nil}
      Operation.start(id, progress, fn _report -> run_access(id, access()) end)
    else
      {:error, :not_found}
    end
  end

  defp run_access(id, address) do
    env_path = Path.join(app_dir(id), ".env")
    previous = read_variables(id)
    variables = Map.put(previous, "APP_BIND", address)
    up = up(id)

    write_private!(env_path, encode_variables(variables))

    with {:error, message} <- compose(id, variables, up) do
      write_private!(env_path, encode_variables(previous))
      compose(id, previous, up)
      {:error, message}
    end
  end

  # An app that was stopped by the user shouldn't start by changing it
  defp up(id) do
    ["up", if(stopped?(id), do: "--no-start", else: "--detach"), "--remove-orphans"]
  end

  defp run_connect(app, mounts) do
    previous = File.read!(compose_path(app.id))
    variables = read_variables(app.id)
    up = ["up", "--detach", "--remove-orphans"]

    File.write!(compose_path(app.id), Mounts.connect(previous, app.folders, mounts))

    with {:error, message} <- compose(app.id, variables, up) do
      File.write!(compose_path(app.id), previous)
      compose(app.id, variables, up)
      {:error, message}
    end
  end

  defp run_install(app, mounts, progress, report) do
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

    write_compose!(app, mounts)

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

  defp write_compose!(app, mounts) do
    App.write_compose!(app, app_dir(app.id))

    if mounts != %{} do
      compose = File.read!(compose_path(app.id))
      File.write!(compose_path(app.id), Mounts.connect(compose, app.folders, mounts))
    end
  end

  # Until its containers are replaced, the app keeps running while the new
  # version is downloaded
  defp run_update(installed, app, progress, report) do
    env_path = Path.join(app_dir(app.id), ".env")
    previous = File.read!(compose_path(app.id))
    previous_env = File.read!(env_path)

    restore = fn ->
      File.write!(compose_path(app.id), previous)
      write_private!(env_path, previous_env)
    end

    # The port and passwords stay, but newer versions can use more variables
    variables = Map.merge(variables(app), read_variables(app.id))
    write_private!(env_path, encode_variables(variables))
    write_compose!(app, connected_folders(installed))

    with :ok <- pull(app.id, variables, &report.(%{progress | percent: &1})) do
      report.(%{progress | step: :restarting, percent: nil})
      up = up(app.id)

      with {:error, message} <- compose(app.id, variables, up) do
        restore.()
        compose(app.id, read_variables(app.id), up)
        {:error, message}
      else
        :ok ->
          App.write_manifest!(app, app_dir(app.id))
          remove_replaced_image(app, previous)
      end
    else
      {:error, message} ->
        restore.()
        {:error, message}
    end
  end

  defp stopped?(id) do
    case Containers.fetch_containers() do
      {:ok, containers} ->
        containers = Enum.filter(containers, &(&1.compose_project == project(id)))
        containers != [] and Enum.all?(containers, &(Container.state(&1) == :stopped))

      {:error, _reason} ->
        false
    end
  end

  # Every update would otherwise take up more space. The images of other sources
  # are common ones, that could be there for something else.
  defp remove_replaced_image(%{source: :linuxserver} = app, previous) do
    with {:ok, %{"services" => %{"server" => %{"image" => image}}}} <- Jason.decode(previous),
         do: Compose.remove_image(app_dir(app.id), image)

    :ok
  end

  defp remove_replaced_image(_app, _previous), do: :ok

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
    {uid, gid} = user()

    %{
      "APP_UID" => uid,
      "APP_GID" => gid,
      "APP_BIND" => access(),
      "APP_PORT" => to_string(free_port(app.port)),
      "APP_TIMEZONE" => timezone(),
      "APP_PASSWORD" => app.id |> secret("password") |> binary_part(0, 24),
      "APP_SECRET" => secret(app.id, "secret")
    }
  end

  # Apps run as the same user as Host, so they can use the same folders. But not
  # as root, which images aren't made for.
  defp user do
    with {uid, 0} when uid != "0\n" <- System.cmd("id", ["-u"]),
         {gid, 0} <- System.cmd("id", ["-g"]) do
      {String.trim(uid), String.trim(gid)}
    else
      _ -> {"1000", "1000"}
    end
  end

  defp timezone do
    with {:ok, localtime} <- Machine.local("/etc/localtime"),
         {:ok, path} <- File.read_link(localtime),
         [_, zone] <- Regex.run(~r{zoneinfo/([\w+/-]+)\z}, path) do
      zone
    else
      _ -> System.get_env("TZ") || "Etc/UTC"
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
    {:ok, ip} = access() |> to_charlist() |> :inet.parse_address()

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

  defp compose_path(id), do: Path.join(app_dir(id), "docker-compose.yml")

  defp config(:catalog_dir) do
    Application.fetch_env!(:host, __MODULE__)[:catalog_dir] ||
      Application.app_dir(:host, "priv/catalog")
  end

  defp config(key), do: :host |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(key)
end
