defmodule Homeyard.Apps do
  @moduledoc """
  The app store: a catalog of apps, and installing them with Docker Compose.

  Installing copies the app's folder from the catalog to the data folder, with
  its variables in `.env`. The manifest is copied once the app has started, so a
  folder with a manifest is an installed app. There is no other record of it.

  Apps keep their data in Docker volumes, or next to these files in their folder.
  It can be kept when uninstalling. The folder is then left without a manifest.
  """

  require Logger

  alias Homeyard.Apps.Adopted
  alias Homeyard.Apps.App
  alias Homeyard.Apps.Archive
  alias Homeyard.Apps.Backup
  alias Homeyard.Apps.Catalog
  alias Homeyard.Apps.Compose
  alias Homeyard.Apps.ComposeFile
  alias Homeyard.Apps.Environment
  alias Homeyard.Apps.Folder
  alias Homeyard.Apps.GpuAccess
  alias Homeyard.Apps.LinuxServer
  alias Homeyard.Apps.Mounts
  alias Homeyard.Apps.Operation
  alias Homeyard.Apps.Project
  alias Homeyard.Containers
  alias Homeyard.Containers.Container
  alias Homeyard.Docker.Client
  alias Homeyard.Folders
  alias Homeyard.Gpu
  alias Homeyard.Machine
  alias Homeyard.Settings
  alias Homeyard.Timezone
  alias Phoenix.PubSub

  @topic "apps"

  def subscribe, do: PubSub.subscribe(Homeyard.PubSub, @topic)

  @doc false
  def broadcast(message), do: PubSub.broadcast(Homeyard.PubSub, @topic, message)

  @doc """
  Lists the apps that can be installed: those in the catalog, and those
  of LinuxServer.io that it doesn't have. Invalid ones are logged and left out.
  """
  @spec list_catalog() :: [App.t()]
  def list_catalog, do: list_available() |> Enum.uniq_by(& &1.id) |> sort()

  @doc """
  Lists the apps of every source. Those of the catalog are first, and one
  of LinuxServer.io can have the same id.
  """
  @spec list_available() :: [App.t()]
  def list_available, do: sort(Catalog.list()) ++ LinuxServer.list()

  @doc """
  Lists the installed apps, in the version that is installed.
  """
  @spec list_installed() :: [App.t()]
  def list_installed,
    do: Enum.reject(read_apps(config(:data_dir)), &(&1.source == :adopted))

  @doc """
  Lists the Compose projects that Homeyard manages, but didn't install.
  """
  @spec list_adopted() :: [App.t()]
  def list_adopted, do: Enum.filter(read_apps(config(:data_dir)), &(&1.source == :adopted))

  @doc """
  The app that a container belongs to, among those that Homeyard manages.
  """
  @spec find_by_container(Container.t()) :: App.t() | nil
  def find_by_container(%{compose_project: nil}), do: nil

  def find_by_container(container),
    do: Enum.find(list_installed() ++ list_adopted(), &(project(&1) == container.compose_project))

  @doc """
  The apps being installed or uninstalled, with their progress.
  """
  @spec list_operations() :: %{App.id() => Operation.progress()}
  defdelegate list_operations, to: Operation, as: :list

  @doc """
  What the operations of a Compose project are listed under, which doesn't have to
  be of an app that Homeyard manages.
  """
  @spec operation_id(App.t() | nil, String.t()) :: String.t()
  def operation_id(%App{id: id}, _project), do: id
  # No app can have a colon in its id
  def operation_id(nil, project), do: "project:" <> project

  @doc """
  Starts or stops all containers of a Compose project, in the background.

  Compose does this in the right order, such as a database before what needs it. It
  knows that from the containers, so the files of the project aren't needed.
  """
  @spec change_project(:start | :stop, String.t()) :: :ok | {:error, String.t()}
  def change_project(action, project) when action in [:start, :stop] do
    app = Enum.find(list_installed() ++ list_adopted(), &(project(&1) == project))
    step = if action == :start, do: :starting, else: :stopping

    # Compose would use a file that it finds in its folder, or in those above it
    command = %{cd: "/", options: ["--project-name", project]}

    case Operation.start(
           operation_id(app, project),
           %{action: action, step: step, percent: nil},
           fn _report -> Compose.exec(command, %{}, [to_string(action)]) end
         ) do
      :ok -> :ok
      {:error, :busy} -> {:error, "Something is already being done with this app"}
    end
  end

  @doc """
  The name of the app's Compose project, prefixed to stay clear of others.
  """
  @spec project(App.id() | App.t()) :: String.t()
  def project(%App{source: :adopted, adopted: adopted}), do: adopted["project"]
  def project(%App{id: id}), do: project(id)
  def project(id), do: "homeyard-" <> id

  @doc """
  The username and password an installed app was set up with, if it has any.
  """
  @spec login(App.t()) :: %{username: String.t(), password: String.t()} | nil
  def login(%App{login: nil}), do: nil

  def login(%App{login: login} = app) do
    variables = read_variables(app.id)

    login =
      if login.username,
        do: Map.update!(login, :username, &(Environment.username(variables) || &1)),
        else: login

    Map.new(login, fn {key, text} ->
      text = text || ""
      {key, Regex.replace(~r/\$\{(\w+)\}/, text, fn _, name -> variables[name] || "" end)}
    end)
  end

  @doc """
  Installs an app from the catalog in the background, with folders of this
  machine connected to it.

  Without a port, it gets its usual one, or the next one that is free. One that uses
  the network of this machine directly always has its usual one. The
  values are for the variables in `Homeyard.Apps.Environment.list/1`, by their name. With
  `gpu?`, it can use the graphics cards of this machine.
  """
  @spec install(App.id(), Mounts.t(), String.t() | nil, map(), boolean()) ::
          :ok | {:error, :busy | :not_found | :already_installed | String.t()}
  def install(id, mounts \\ %{}, port \\ nil, values \\ %{}, gpu? \\ false) do
    cond do
      find(list_installed(), id) ->
        {:error, :already_installed}

      app = find(list_catalog(), id) ->
        with true <-
               App.supported?(app) || {:error, "#{app.name} needs a newer version of Homeyard"},
             {:ok, port} <- pick_port(app, port),
             {:ok, variables} <- Environment.variables(app, values),
             :ok <- validate_gpu(app, gpu?),
             do: start_install(%{app | port: port, variables: variables}, mounts, gpu?)

      true ->
        {:error, :not_found}
    end
  end

  # Docker can't give it another one, so it wouldn't work next to what has it now
  defp pick_port(%{host_network: true, port: port} = app, _port) do
    text = to_string(port)

    if text in ports_of_apps() or port_taken?(%{port: text, address: "0.0.0.0"}),
      do: {:error, "#{app.name} can only use port #{port}, and something else already does"},
      else: {:ok, port}
  end

  defp pick_port(app, port) when port in [nil, ""], do: {:ok, app.port}
  defp pick_port(app, port), do: read_port(app.id, port)

  @doc """
  The port of this machine that an installed app of the store is opened on.
  """
  @spec port(App.t()) :: String.t() | nil
  def port(app), do: read_variables(app.id)["APP_PORT"]

  @doc """
  Changes the port of an installed app of the store, which restarts it.
  """
  @spec change_port(App.id(), String.t()) :: :ok | {:error, :busy | :not_found | String.t()}
  def change_port(id, port) do
    with %App{source: source, host_network: false} when source != :compose <-
           find(list_installed(), id) || {:error, :not_found},
         {:ok, port} <- read_port(id, port) do
      progress = %{action: :port, step: :restarting, percent: nil}
      changes = %{"APP_PORT" => to_string(port)}
      Operation.start(id, progress, fn _report -> change_variables(id, changes) end)
    else
      %App{} -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  The values that were chosen for the variables of an installed app of the store,
  by their name in `Homeyard.Apps.Environment.list/1`.
  """
  @spec values(App.t()) :: map()
  def values(app), do: Environment.chosen(app, read_variables(app.id), variables(app))

  @doc """
  Changes the variables of an installed app of the store, which restarts it. Those
  without a value get their default.

  It goes back to the old ones when the app doesn't start.
  """
  @spec change_values(App.id(), map()) :: :ok | {:error, :busy | :not_found | String.t()}
  def change_values(id, values) do
    with %App{source: source} = app when source != :compose <-
           find(list_installed(), id) || {:error, :not_found},
         {:ok, chosen} <- Environment.variables(app, values) do
      progress = %{action: :configure, step: :restarting, percent: nil}
      Operation.start(id, progress, fn _report -> run_change_values(app, chosen) end)
    else
      %App{} -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Whether an installed app can use the graphics cards of this machine.
  """
  @spec gpu?(App.t()) :: boolean()
  def gpu?(%{gpu: nil}), do: false

  def gpu?(app) do
    case File.read(compose_path(app.id)) do
      {:ok, compose} -> GpuAccess.on?(compose)
      {:error, _reason} -> false
    end
  end

  @doc """
  Changes whether an installed app can use the graphics cards, which restarts it.

  It goes back when the app doesn't start.
  """
  @spec change_gpu(App.id(), boolean()) :: :ok | {:error, :busy | :not_found | String.t()}
  def change_gpu(id, on?) do
    with %App{} = app <- find(list_installed(), id) || {:error, :not_found},
         :ok <- validate_gpu(app, on?) do
      progress = %{action: :configure, step: :restarting, percent: nil}

      Operation.start(id, progress, fn _report ->
        run_change_files(app, read_variables(id), &GpuAccess.put(&1, on?, Gpu.list()))
      end)
    end
  end

  defp validate_gpu(_app, false), do: :ok

  defp validate_gpu(%{gpu: nil} = app, true),
    do: {:error, "#{app.name} can't use a graphics card"}

  defp validate_gpu(_app, true) do
    if Enum.any?(Gpu.list(), & &1.ready?),
      do: :ok,
      else: {:error, "This machine has no graphics card that apps can use"}
  end

  defp run_change_values(%{id: id} = app, chosen) do
    names = for %{managed: nil, variable: variable} <- Environment.list(app), do: variable
    defaults = app |> variables() |> Map.take(names)

    variables =
      id |> read_variables() |> Map.drop(names) |> Map.merge(defaults) |> Map.merge(chosen)

    run_change_files(app, variables, &Environment.put(&1, app, variables))
  end

  # Starts the app with another Compose file, and goes back when that fails
  defp run_change_files(%{id: id} = app, variables, change) do
    previous = read_files(app_dir(id))
    start? = not Project.stopped?(project(id))
    up = up(id)

    result =
      rescue_errors(fn ->
        App.write_private!(Path.join(app_dir(id), ".env"), encode_variables(variables))
        App.write_private!(compose_path(id), change.(previous.compose))

        with :ok <- compose(id, variables, up),
             do: if(start?, do: check_started(app, variables), else: :ok)
      end)

    with {:error, message} <- result do
      write_files!(app_dir(id), previous)

      case compose(id, read_variables(id), up) do
        :ok -> {:error, "#{message}\n\nHomeyard went back to how the app was before"}
        {:error, other} -> {:error, "#{message}\n\nGoing back also failed: #{other}"}
      end
    end
  end

  defp read_port(id, text) do
    port = ComposeFile.port_number(text)
    variables = read_variables(id)
    address = variables["APP_BIND"] || access()

    cond do
      port == nil ->
        {:error, "Use a number from 1 to 65535"}

      to_string(port) == variables["APP_PORT"] ->
        {:ok, port}

      to_string(port) in ports_of_apps() or
          port_taken?(%{port: to_string(port), address: address}) ->
        {:error, taken_message(to_string(port))}

      true ->
        {:ok, port}
    end
  end

  @doc """
  Values for variables that many Compose files use for the same thing.
  """
  @spec suggested_variables() :: map()
  def suggested_variables do
    {uid, gid} = user()
    %{"PUID" => uid, "PGID" => gid, "TZ" => Timezone.get()}
  end

  @doc """
  Checks a Compose file of the user, without running anything in it.

  The attributes are its `:text`, a `:name` and `:logo` for the app, and the
  `:variables`. It can have the `:folders` and `:ports` that were picked instead of
  those in the file, and the `:id` of an installed app that it is for. The
  variables that the file uses are returned with either result.

  A port that can't be used has a `:problem`, as another one can still be picked.
  """
  @spec check_compose(map()) ::
          {:ok, ComposeFile.review(), [ComposeFile.variable()]}
          | {:error, String.t(), [ComposeFile.variable()]}
  def check_compose(attrs) do
    with {:ok, _app, review, variables} <- read_compose(attrs), do: {:ok, review, variables}
  end

  @doc """
  Installs the app of a Compose file in the background.
  """
  @spec install_compose(map()) :: {:ok, App.id()} | {:error, String.t()}
  def install_compose(attrs) do
    with {:ok, app, review, _variables} <- read_compose(Map.delete(attrs, :id)),
         :ok <- validate_ports(review),
         :ok <- start_install(app, %{}) do
      {:ok, app.id}
    else
      {:error, message, _variables} -> {:error, message}
      {:error, :busy} -> {:error, "Something is already being done with an app of this name"}
      {:error, message} -> {:error, message}
    end
  end

  @doc """
  What an installed app of a Compose file was made of, to change it.
  """
  @spec compose_source(App.id()) :: {:ok, App.t(), String.t(), map()} | {:error, :not_found}
  def compose_source(id) do
    with %App{source: :compose} = app <- find(list_installed(), id),
         {:ok, text} <- File.read(Path.join(app_dir(id), Folder.original())) do
      {:ok, app, text, Map.delete(read_variables(id), "APP_BIND")}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Changes an installed app of a Compose file in the background, which restarts it.

  This takes the same attributes as `check_compose/1`, with the `:id` of the app.
  The app is backed up first, and goes back to that when it doesn't start. See
  `update/2` for the option to do without.
  """
  @spec edit_compose(map(), keyword()) :: :ok | {:error, String.t()}
  def edit_compose(%{id: id} = attrs, opts \\ []) do
    progress = %{action: :edit, step: :downloading, percent: 0}
    backup? = Keyword.get(opts, :backup, true)

    with {:ok, app, review, _variables} <- read_compose(attrs),
         :ok <- validate_ports(review),
         installed = find(list_installed(), id),
         :ok <- Operation.start(id, progress, &run_edit(installed, app, backup?, progress, &1)) do
      :ok
    else
      {:error, message, _variables} -> {:error, message}
      {:error, :busy} -> {:error, "Something is already being done with this app"}
      {:error, message} -> {:error, message}
    end
  end

  @doc """
  Downloads the newest images for an installed app of a Compose file, and restarts
  what changed. The file stays as it is. This works like `edit_compose/2`.
  """
  @spec update_images(App.id(), keyword()) :: :ok | {:error, :not_found | String.t()}
  def update_images(id, opts \\ []) do
    with {:ok, app, text, variables} <- compose_source(id) do
      edit_compose(
        %{
          id: id,
          name: app.name,
          logo: app.logo,
          text: text,
          variables: variables,
          folders: app.chosen_folders,
          ports: app.chosen_ports
        },
        opts
      )
    end
  end

  defp read_compose(%{text: text, variables: values} = attrs) do
    name = String.trim(attrs.name)
    installed = attrs[:id] && find(list_installed(), attrs.id)
    id = attrs[:id] || compose_id(name)
    logo = if attrs.logo not in [nil, ""], do: String.trim(attrs.logo)

    # Changing the setting for new apps doesn't change this one
    bind = (installed && read_variables(id)["APP_BIND"]) || access()
    values = Map.put(values, "APP_BIND", bind)
    choices = %{folders: attrs[:folders] || %{}, ports: attrs[:ports] || %{}}

    with :ok <- validate_compose_name(id, name, attrs[:id], installed),
         :ok <- validate_logo(logo),
         :ok <- validate_values(values),
         labels = %{name: name, logo: logo},
         {:ok, review, variables} <-
           ComposeFile.review(text, config(:data_dir), project(id), values, labels, choices) do
      with {:ok, containers} <- validate_free(review, id) do
        app = %App{
          id: id,
          name: name,
          version: image_version(review.image),
          tagline: "From your own Compose file",
          port: nil,
          source: :compose,
          logo: logo,
          compose: review.compose,
          original: text,
          variables: values,
          chosen_folders: review.chosen,
          chosen_ports: review.chosen_ports
        }

        {:ok, app, %{review | ports: check_ports(review.ports, bind, own_ports(containers, id))},
         variables}
      else
        {:error, message} -> {:error, message, variables}
      end
    else
      {:error, message} -> {:error, message, []}
      {:error, message, variables} -> {:error, message, variables}
    end
  end

  # Those can be used again, as the app is replaced
  defp own_ports(containers, id) do
    for container <- containers,
        container.compose_project == project(id),
        %{"PublicPort" => port} = binding <- container.raw["Ports"],
        do: {to_string(port), binding["Type"] || "tcp"}
  end

  defp check_ports(ports, bind, own) do
    {ports, _seen} =
      Enum.map_reduce(ports, [], fn port, seen ->
        port = %{port | address: port.address || bind}
        id = {port.address, port.port, port.protocol}

        problem =
          cond do
            port.problem -> port.problem
            port.port != "" and id in seen -> "This is already used for another port of this app"
            {port.port, port.protocol} in own -> nil
            port.protocol == "tcp" and port_taken?(port) -> taken_message(port.port)
            true -> nil
          end

        {%{port | problem: problem}, [id | seen]}
      end)

    ports
  end

  defp taken_message(port) do
    free = free_port(String.to_integer(port) + 1)
    "Port #{port} is already in use on this machine. #{free} is free"
  end

  defp validate_ports(review) do
    case Enum.find(review.ports, & &1.problem) do
      nil -> :ok
      port -> {:error, port.problem}
    end
  end

  defp compose_id(name) do
    name
    |> String.normalize(:nfd)
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> String.slice(0, 40)
    |> String.trim("-")
  end

  defp validate_compose_name(id, name, edited, installed) do
    cond do
      edited && !installed ->
        {:error, "This app isn't installed anymore"}

      name == "" ->
        {:error, "Give the app a name"}

      id == "" or not String.valid?(name) or String.length(name) > 60 ->
        {:error, "Use a shorter name, with letters or digits"}

      edited ->
        :ok

      # A page of the store
      id in ["new", "adopt"] ->
        {:error, "Use another name"}

      find(list_installed() ++ list_adopted(), id) ->
        {:error, "There is already an app named #{name}"}

      find(list_catalog(), id) ->
        {:error, "The store has an app named #{name}. Install that one, or use another name"}

      true ->
        :ok
    end
  end

  defp validate_logo(nil), do: :ok

  defp validate_logo(logo) do
    case URI.new(logo) do
      {:ok, %URI{scheme: "https", host: host}} when host not in [nil, ""] -> :ok
      _ -> {:error, "The address of the icon must start with https://"}
    end
  end

  # They are kept with one on each line
  defp validate_values(values) do
    case Enum.find(values, fn {_name, value} -> value =~ ~r/[\r\n\0]/ end) do
      nil -> :ok
      {name, _value} -> {:error, "#{name} can only have one line"}
    end
  end

  # Docker would only find out halfway, or use the data of something else
  defp validate_free(review, id) do
    with {:ok, containers} <- Containers.fetch_containers(),
         {:ok, volumes} <- Client.list_volumes() do
      names =
        for %{raw: %{"Names" => names}} = container <- containers,
            container.compose_project != project(id),
            "/" <> name <- names,
            do: name

      container = Enum.find(review.containers, &(&1 in names))
      names_of_volumes = for %{chosen: nil, name: name} <- review.volumes, do: name

      volume =
        Enum.find(volumes, fn volume ->
          volume["Name"] in names_of_volumes and
            volume["Labels"]["com.docker.compose.project"] != project(id)
        end)

      cond do
        container ->
          {:error, "There is already a container named #{container}"}

        volume ->
          {:error,
           "The volume #{volume["Name"]} is already there, and is from something else. Remove its name from the file, or use another one"}

        true ->
          {:ok, containers}
      end
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      {:error, reason} -> {:error, Client.error_message(reason)}
    end
  end

  defp port_taken?(%{port: port, address: address}) do
    with {port, ""} <- Integer.parse(port),
         {:ok, ip} <- address |> to_charlist() |> :inet.parse_address(),
         {:error, :eaddrinuse} <- listen(ip, port) do
      true
    else
      _ -> false
    end
  end

  defp image_version(image) do
    case Regex.run(~r{:([^:/@]+)(?:@.*)?\z}, image) do
      [_, version] -> version
      nil -> "latest"
    end
  end

  @doc """
  The apps that were uninstalled, but still have a backup.
  """
  @spec list_backed_up() :: [App.t()]
  def list_backed_up do
    installed = MapSet.new(list_installed(), & &1.id)
    Enum.reject(Backup.list_apps(), &(&1.id in installed))
  end

  defp start_install(app, mounts, gpu? \\ false) do
    with {:ok, mounts} <- validate_mounts(app, mounts, kept_folders(app.id)) do
      progress = %{action: :install, step: :preparing, percent: nil}
      Operation.start(app.id, progress, &run_install(app, mounts, gpu?, progress, &1))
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
  The standard folders to connect when installing an app, by the folder in the app.
  Data that was kept in another place stays there.
  """
  @spec standard_folders(App.t()) :: Mounts.t()
  def standard_folders(app) do
    kept = kept_folders(app.id)

    for %{path: target, standard: standard} when standard != nil <- app.folders,
        not is_map_key(kept, target),
        path = Folders.standard(standard),
        into: %{},
        do: {target, path}
  end

  @doc """
  The connected folders of an installed app that have its own files.
  """
  @spec connected_data(App.t()) :: Mounts.t()
  def connected_data(app), do: app |> connected_folders() |> Map.take(data_paths(app))

  @doc """
  Where an app that was uninstalled had its own files, if its data was kept. That
  is by the folder in the app, and `nil` for those that Docker keeps.
  """
  @spec kept_folders(App.id()) :: %{String.t() => Path.t() | nil}
  def kept_folders(id) do
    with {:ok, text} <- File.read(kept_folders_path(id)),
         {:ok, %{} = folders} <- Jason.decode(text) do
      folders
    else
      _ -> %{}
    end
  end

  @doc """
  Changes the connected folders of an installed app, which restarts it.

  Those with the app's own files need `move_folder/3`, as the files would stay in
  the old place, and the app would look empty.
  """
  @spec connect_folders(App.id(), Mounts.t()) :: :ok | {:error, :busy | :not_found | String.t()}
  def connect_folders(id, mounts) do
    with %App{} = app <- find(list_installed(), id) || {:error, :not_found},
         {:ok, mounts} <- validate_mounts(app, mounts, connected_folders(app)),
         :ok <- validate_data_folders(app, connected_folders(app), mounts) do
      progress = %{action: :connect, step: :restarting, percent: nil}
      Operation.start(id, progress, fn _report -> run_connect(app, mounts) end)
    end
  end

  @doc """
  Moves an app's own files to another folder in the background. They come from the
  folder that is connected now, or from their volume.

  The app is stopped while they are copied, and goes on with the old ones when
  something fails. Those are never deleted: a folder belongs to the user, and for
  a volume there is `delete_old_volume/2`.
  """
  @spec move_folder(App.id(), String.t(), Path.t()) ::
          :ok | {:error, :busy | :not_found | String.t()}
  def move_folder(id, target, path) do
    with %App{} = app <- find(list_installed(), id) || {:error, :not_found},
         true <- target in data_paths(app) || {:error, "#{app.name} has no files in #{target}"},
         {:ok, to} <- Folders.validate(path),
         from = connected_folders(app)[target],
         :ok <- validate_move(from, to) do
      progress = %{action: :move, step: :stopping, percent: nil}

      Operation.start(id, progress, fn report ->
        run_move(app, target, from, to, &report.(Map.merge(progress, &1)))
      end)
    end
  end

  defp validate_move(from, to) do
    cond do
      from == to ->
        {:error, "The files are already in #{to}"}

      # It would be copied into itself
      from != nil and Machine.relative(to, from) != nil ->
        {:error, "#{to} is inside the folder that the files are in now"}

      not Folders.empty?(to) ->
        {:error, "#{to} isn't empty. Pick an empty folder, so no files get mixed up"}

      true ->
        :ok
    end
  end

  @doc """
  The volumes that still have the files of an app from before a folder was used
  instead, by the folder in the app.
  """
  @spec old_volumes(App.t()) :: %{String.t() => String.t()}
  def old_volumes(app) do
    with [_ | _] = paths <- app |> connected_data() |> Map.keys(),
         {:ok, volumes} <- Client.list_volumes(project(app)) do
      names = Map.new(volumes, &{&1["Labels"]["com.docker.compose.volume"], &1["Name"]})

      for {path, volume} <- app.id |> compose_path() |> File.read!() |> Mounts.replaced(),
          path in paths,
          name = names[volume],
          into: %{},
          do: {path, name}
    else
      _ -> %{}
    end
  end

  @doc """
  Deletes what is left in Docker of files that were moved to a folder. Docker
  refuses it for a volume that a container has.
  """
  @spec delete_old_volume(App.id(), String.t()) ::
          :ok | {:error, :busy | :not_found | String.t()}
  def delete_old_volume(id, target) do
    app = find(list_installed(), id)

    cond do
      is_map_key(list_operations(), id) -> {:error, :busy}
      name = app && old_volumes(app)[target] -> Client.delete_volume(name)
      true -> {:error, :not_found}
    end
  end

  @doc """
  The installed apps that have another version in the catalog, and whether they
  can be updated to it.

  An app stays with the source that it was installed from, also when the store
  now has one of another source instead. That keeps its data in another way.
  """
  @spec list_updates() :: %{App.id() => {:available | :blocked | :unsupported, App.t()}}
  def list_updates do
    available = Map.new(list_available(), &{{&1.source, &1.id}, &1})

    for installed <- list_installed(),
        app = available[{installed.source, installed.id}],
        update = App.update(installed, app),
        into: %{},
        do: {installed.id, {update, app}}
  end

  @doc """
  Updates an installed app to the version in the catalog, in the background.

  The app is backed up first, and isn't updated when that fails. It goes back to
  that backup when the new version doesn't start, or stops right away. With
  `backup: false` it can only go back to the old version, and not to its data.
  """
  @spec update(App.id(), keyword()) :: :ok | {:error, :busy | :not_found | String.t()}
  def update(id, opts \\ []) do
    case list_updates()[id] do
      {:available, app} ->
        installed = find(list_installed(), id)
        progress = %{action: :update, step: :downloading, percent: 0}
        backup? = Keyword.get(opts, :backup, true)
        Operation.start(id, progress, &run_update(installed, app, backup?, progress, &1))

      {:blocked, app} ->
        {:error, "#{app.name} can't skip a major version"}

      {:unsupported, app} ->
        {:error, "This version of #{app.name} needs a newer version of Homeyard"}

      nil ->
        {:error, :not_found}
    end
  end

  # Those that it had before stay usable when their place is removed
  defp validate_mounts(app, mounts, before) do
    targets = Enum.map(app.folders, & &1.path)

    Enum.reduce_while(mounts, {:ok, %{}}, fn {target, path}, {:ok, valid} ->
      with true <- target in targets || {:error, "#{app.name} has no folder #{target}"},
           {:ok, real} <- validate_folder(path, before[target]) do
        {:cont, {:ok, Map.put(valid, target, real)}}
      else
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  defp validate_folder(path, path), do: Folders.validate_kept(path)
  defp validate_folder(path, _before), do: Folders.validate(path)

  defp validate_data_folders(app, connected, mounts) do
    case Enum.find(data_paths(app), &(connected[&1] != mounts[&1])) do
      nil -> :ok
      path -> {:error, "#{path} of #{app.name} can only be changed by moving its files"}
    end
  end

  defp data_paths(app), do: for(%{data: true, path: path} <- app.folders, do: path)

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
  Whether someone chose who can open apps, as it is only asked once.
  """
  @spec access_chosen?() :: boolean()
  def access_chosen?, do: Settings.get("apps_access") != nil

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
  The installed apps that can still be opened on another address. That leaves out
  those that use the network of this machine directly, as they can't be changed.
  """
  @spec list_other_access() :: [App.t()]
  def list_other_access do
    access = access()

    Enum.filter(
      list_installed(),
      &(not &1.host_network and read_variables(&1.id)["APP_BIND"] != access)
    )
  end

  @doc """
  Whether `apply_access/2` can open an app to other devices. It can't when the app isn't
  from Homeyard, or has an address of its own in its Compose file.
  """
  @spec can_allow_access?(App.t()) :: boolean()
  def can_allow_access?(%App{source: :adopted}), do: false

  def can_allow_access?(%App{id: id}) do
    with "127." <> _ <- read_variables(id)["APP_BIND"],
         {:ok, text} <- File.read(compose_path(id)) do
      text =~ "${APP_BIND}"
    else
      _ -> false
    end
  end

  @doc """
  Gives an installed app the current address in the background, or another one, which
  restarts it.
  """
  @spec apply_access(App.id(), String.t()) :: :ok | {:error, :busy | :not_found}
  def apply_access(id, address \\ access()) do
    if find(list_installed(), id) do
      progress = %{action: :access, step: :restarting, percent: nil}
      changes = %{"APP_BIND" => address}
      Operation.start(id, progress, fn _report -> change_variables(id, changes) end)
    else
      {:error, :not_found}
    end
  end

  defp change_variables(id, changes) do
    env_path = Path.join(app_dir(id), ".env")
    previous = read_variables(id)
    variables = Map.merge(previous, changes)
    up = up(id)

    App.write_private!(env_path, encode_variables(variables))

    with {:error, message} <- compose(id, variables, up) do
      App.write_private!(env_path, encode_variables(previous))
      compose(id, previous, up)
      {:error, message}
    end
  end

  # An app that was stopped by the user shouldn't start by changing it
  defp up(id), do: up_args(not Project.stopped?(project(id)))

  @doc """
  The backups of an app, with the newest first. They are kept when it is uninstalled.
  """
  @spec list_backups(App.id()) :: [Backup.t()]
  defdelegate list_backups(id), to: Backup, as: :list

  @doc """
  Backs up an installed app in the background: its data, settings and version.

  The app is stopped in the meantime, as a copy of files that are being changed
  may be useless. Connected folders aren't part of the backup.
  """
  @spec backup(App.id()) :: :ok | {:error, :busy | :not_found}
  def backup(id) do
    if app = find(list_installed(), id) do
      progress = %{action: :backup, step: :stopping, percent: nil}

      Operation.start(id, progress, fn report ->
        with {:ok, _backup} <- make_backup(app, :manual, true, &report.(Map.merge(progress, &1))),
             do: :ok
      end)
    else
      {:error, :not_found}
    end
  end

  @doc """
  Goes back to a backup in the background, also when the app was uninstalled.

  The current state is backed up first. The app keeps its address, port and
  connected folders, as those are about this machine. But its own files are used
  from where they were when the backup was made.
  """
  @spec restore(App.id(), Backup.id()) :: :ok | {:error, :busy | :not_found}
  def restore(id, backup_id) do
    if backup = Backup.get(id, backup_id) do
      progress = %{action: :restore, step: :checking, percent: nil}

      Operation.start(id, progress, fn report ->
        run_restore(backup, &report.(Map.merge(progress, &1)))
      end)
    else
      {:error, :not_found}
    end
  end

  @doc """
  Deletes a backup, unless something is being done with the app.
  """
  @spec delete_backup(App.id(), Backup.id()) :: :ok | {:error, :busy | :not_found}
  def delete_backup(id, backup_id) do
    cond do
      is_map_key(list_operations(), id) -> {:error, :busy}
      backup = Backup.get(id, backup_id) -> Backup.delete(backup)
      true -> {:error, :not_found}
    end
  end

  @doc """
  Continues what was interrupted when Homeyard was stopped, as it leaves apps stopped
  or without their data.
  """
  @spec resume_interrupted() :: :ok
  def resume_interrupted do
    Adopted.resume_interrupted()

    # The Compose file has the old place until everything was copied
    for path <- Path.wildcard(moving_path("*"), match_dot: true) do
      ".moving-" <> id = Path.basename(path)
      Logger.warning("Homeyard was stopped while it moved the files of #{id}")

      Operation.start(id, %{action: :move, step: :starting, percent: nil}, fn _report ->
        with :ok <- compose(id, read_variables(id), up_args(true)), do: File.rm(path)
      end)
    end

    Enum.each(Backup.list_interrupted(), fn
      {id, {:backup, running?}} ->
        Logger.warning("Homeyard was stopped while it made a backup of #{id}")
        progress = %{action: :backup, step: :starting, percent: nil}

        Operation.start(id, progress, fn _report ->
          with :ok <- if(running?, do: compose(id, read_variables(id), ["start"]), else: :ok),
               do: Backup.discard(id)
        end)

      {id, {:restore, restoring}} ->
        Logger.warning("Homeyard was stopped while it restored a backup of #{id}")
        progress = %{action: :restore, step: :restoring, percent: 0}

        Operation.start(id, progress, fn report ->
          backup = Backup.get(id, restoring["backup"])
          safety = Backup.get(id, restoring["safety"])
          report = &report.(Map.merge(progress, &1))

          # Without Docker, this is tried again the next time
          with {:ok, _running?} <- running?(id) do
            if backup do
              replace(backup, safety, restoring["running"], report)
            else
              Backup.delete_restoring(id)
              {:error, "The backup is gone"}
            end
          end
        end)
    end)
  end

  defp make_backup(app, kind, restart?, report) do
    id = app.id

    with {:ok, running?} <- running?(id) do
      variables = read_variables(id)
      backup = Backup.start(app, kind, running?)

      saved =
        rescue_errors(fn ->
          report.(%{step: :stopping})

          with :ok <- if(running?, do: stop(id, variables), else: :ok),
               save_report = &report.(%{step: :saving, bytes: &1}),
               {:ok, backup} <- Backup.save(backup, app_dir(id), project(id), save_report),
               # Such as with the button on another page
               {:ok, false} <- running?(id) do
            {:ok, backup}
          else
            {:ok, true} -> {:error, "#{app.name} was started while its backup was made"}
            {:error, message} -> {:error, message}
          end
        end)

      started =
        if running? and (restart? or match?({:error, _}, saved)) do
          report.(%{step: :starting})
          compose(id, variables, ["start"])
        else
          :ok
        end

      case {saved, started} do
        {{:ok, backup}, :ok} ->
          {:ok, Backup.finish(backup)}

        {{:ok, backup}, {:error, message}} ->
          Backup.finish(backup)
          {:error, "The backup was made, but #{app.name} didn't start again: #{message}"}

        {{:error, message}, :ok} ->
          Backup.discard(id)
          {:error, message}

        {{:error, message}, {:error, other}} ->
          Backup.discard(id)
          {:error, "#{message}. #{app.name} also didn't start again: #{other}"}
      end
    end
  end

  # A database gets some time to write everything
  defp stop(id, variables), do: compose(id, variables, ["stop", "--timeout", "60"])

  # Everything that can go wrong early is done before the app is touched
  defp run_restore(%{app_id: id} = backup, report) do
    report.(%{step: :checking})
    installed = find(list_installed(), id)

    with :ok <- Backup.verify(backup),
         {:ok, running?} <- running?(id),
         :ok <- validate_no_leftovers(id, installed),
         :ok <- validate_restored_data(backup),
         report.(%{step: :downloading, percent: 0}),
         :ok <- pull_backup(backup, &report.(%{step: :downloading, percent: &1})),
         {:ok, safety} <- make_safety_backup(installed, report) do
      Backup.put_restoring(id, %{
        backup: backup.id,
        safety: safety && safety.id,
        running: running?
      })

      replace(backup, safety, running?, report)
    end
  end

  # There is no backup to be made of this data, as the version it is from isn't
  # known anymore. Installing the app again uses it.
  defp validate_no_leftovers(id, nil) do
    with {:ok, volumes} <- Client.list_volumes(project(id)) do
      if volumes == [] and not Folder.data?(app_dir(id)) do
        :ok
      else
        {:error,
         "The data from before it was uninstalled is still there. Install the app first, so that data can be backed up before it is replaced"}
      end
    end
  end

  defp validate_no_leftovers(_id, _installed), do: :ok

  # Without them, the app would only have what refers to those files
  defp validate_restored_data(backup) do
    path = Backup.files_path(backup)

    with {:ok, app} <- App.read(path) do
      current = connected_folders(app)
      connected = path |> Path.join("docker-compose.yml") |> File.read!() |> Mounts.connected()

      connected
      |> Map.take(data_paths(app))
      |> Enum.reject(fn {target, folder} -> current[target] == folder end)
      |> Enum.find_value(:ok, fn {_target, folder} ->
        with {:error, message} <- Folders.validate_kept(folder),
             do: {:error, "The files of #{app.name} were in #{folder}. #{message}"},
             else: (_ -> nil)
      end)
    end
  end

  # The image can be gone from the internet, but still be here
  defp pull_backup(backup, report) do
    path = Backup.files_path(backup)
    pull(path, project(backup.app_id), read_env(path), ["pull", "--policy", "missing"], report)
  end

  defp make_safety_backup(nil, _report), do: {:ok, nil}
  defp make_safety_backup(app, report), do: make_backup(app, :restore, false, report)

  # From here on the app has no data until this is done, or undone
  defp replace(%{app_id: id} = backup, safety, running?, report) do
    result = rescue_errors(fn -> load_backup(backup, restored_files(backup), true, report) end)

    result =
      case {result, safety} do
        {:ok, _safety} ->
          # Only the last one is kept, as they would fill up the disk
          for old <- Backup.list(id),
              old.kind == :restore and old.id != (safety && safety.id) and old.id != backup.id,
              do: Backup.delete(old)

          :ok

        {{:error, message}, nil} ->
          compose(id, read_variables(id), ["down", "--volumes", "--remove-orphans"])
          Folder.delete(app_dir(id))
          {:error, message}

        {{:error, message}, safety} ->
          undo = fn ->
            load_backup(safety, read_files(Backup.files_path(safety)), running?, report)
          end

          case rescue_errors(undo) do
            :ok ->
              Backup.delete(safety)
              {:error, "#{message}. Everything was put back as it was"}

            {:error, other} ->
              {:error,
               "#{message}. Going back also failed: #{other}. The backup from before restoring still has your data"}
          end
      end

    Backup.delete_restoring(id)
    result
  end

  defp load_backup(%{app_id: id} = backup, files, start?, report) do
    path = app_dir(id)
    report.(%{step: :restoring, percent: 0})

    with :ok <- remove_containers(id),
         {:ok, replaced} <- Folder.set_aside(path),
         restoring = &report.(%{step: :restoring, percent: &1}),
         :ok <- Backup.load(backup, path, project(id), restoring) do
      File.mkdir_p!(path)
      write_files!(path, files)

      report.(%{step: :starting, percent: nil})
      up = if start?, do: "--detach", else: "--no-start"

      with :ok <- compose(id, read_variables(id), ["up", up, "--remove-orphans"]) do
        # The app works, so this isn't worth going back for
        with {:error, message} <- Folder.delete(replaced), do: Logger.warning(message)
        :ok
      end
    end
  end

  defp remove_containers(id) do
    if File.exists?(compose_path(id)),
      do: compose(id, read_variables(id), ["down", "--remove-orphans"]),
      else: :ok
  end

  defp write_files!(path, files) do
    App.write_private!(Path.join(path, ".env"), files.env)
    App.write_private!(Path.join(path, "docker-compose.yml"), files.compose)

    if files.original,
      do: App.write_private!(Path.join(path, Folder.original()), files.original)

    File.write!(Path.join(path, App.manifest()), files.manifest)
  end

  defp read_files(path) do
    %{
      env: File.read!(Path.join(path, ".env")),
      compose: File.read!(Path.join(path, "docker-compose.yml")),
      manifest: File.read!(Path.join(path, App.manifest())),
      original:
        case File.read(Path.join(path, Folder.original())) do
          {:ok, original} -> original
          {:error, _reason} -> nil
        end
    }
  end

  # The passwords have to be those of the data. The rest is about this machine,
  # which may have changed since the backup.
  defp restored_files(%{app_id: id} = backup) do
    path = Backup.files_path(backup)
    files = read_files(path)
    variables = read_env(path)

    {:ok, app} = App.read(path)
    current = read_variables(id)

    port =
      case {app.source, current["APP_PORT"]} do
        # It has the ports of its own file
        {:compose, _port} ->
          variables["APP_PORT"]

        {_source, nil} when app.host_network ->
          to_string(app.port)

        {_source, nil} ->
          variables["APP_PORT"] |> String.to_integer() |> free_port() |> to_string()

        {_source, port} ->
          port
      end

    kept = %{"APP_BIND" => current["APP_BIND"] || access()}
    kept = if port, do: Map.put(kept, "APP_PORT", port), else: kept

    compose =
      if app.folders == [],
        do: files.compose,
        else: Mounts.connect(files.compose, app.folders, restored_folders(app, files.compose))

    compose = if app.gpu, do: restored_gpu(app, compose), else: compose

    %{files | env: encode_variables(Map.merge(variables, kept)), compose: compose}
  end

  # As it is now, or as it was for an app that was uninstalled. The cards can be others
  defp restored_gpu(app, compose) do
    on? =
      case File.read(compose_path(app.id)) do
        {:ok, current} -> GpuAccess.on?(current)
        {:error, _reason} -> GpuAccess.on?(compose)
      end

    GpuAccess.put(compose, on?, Gpu.list())
  end

  defp restored_folders(app, compose) do
    # The backup belongs to the files in there, and not to those of another folder
    data = compose |> Mounts.connected() |> Map.take(data_paths(app))

    case File.read(compose_path(app.id)) do
      {:ok, current} ->
        current |> Mounts.connected() |> Map.drop(data_paths(app)) |> Map.merge(data)

      # The app wouldn't start with a folder that is gone
      {:error, _reason} ->
        for {target, path} <- Mounts.connected(compose),
            {:ok, real} <- [Folders.validate_kept(path)],
            into: data,
            do: {target, real}
    end
  end

  defp running?(id) do
    case Containers.fetch_containers() do
      {:ok, containers} ->
        {:ok,
         Enum.any?(
           containers,
           &(&1.compose_project == project(id) and Container.state(&1) != :stopped)
         )}

      {:error, reason} ->
        {:error, Client.error_message(reason)}
    end
  end

  defp rescue_errors(fun) do
    fun.()
  rescue
    error ->
      Logger.error(Exception.format(:error, error, __STACKTRACE__))
      {:error, Exception.message(error)}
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

  defp run_move(%{id: id} = app, target, from, to, report) do
    previous = File.read!(compose_path(id))
    variables = read_variables(id)

    with {:ok, running?} <- running?(id),
         {:ok, image} <- Archive.image(app_dir(id)),
         {:ok, source} <- move_source(id, previous, target, from) do
      # To start it again if Homeyard is stopped in the meantime
      if running?, do: File.touch!(moving_path(id))

      moved =
        rescue_errors(fn ->
          report.(%{step: :stopping})

          with :ok <- if(running?, do: stop(id, variables), else: :ok),
               copying = &report.(%{step: :copying, bytes: &1}),
               :ok <- Archive.copy(id, image, source, to, copying),
               # Such as with the button on another page
               {:ok, false} <- running?(id) do
            report.(%{step: :restarting})
            mounts = previous |> Mounts.connected() |> Map.put(target, to)
            File.write!(compose_path(id), Mounts.connect(previous, app.folders, mounts))

            with :ok <- compose(id, variables, up_args(running?)),
                 do: if(running?, do: check_started(app, variables), else: :ok)
          else
            {:ok, true} -> {:error, "#{app.name} was started while its files were copied"}
            {:error, message} -> {:error, message}
          end
        end)

      with {:error, message} <- moved do
        File.write!(compose_path(id), previous)
        back = compose(id, variables, up_args(running?))
        File.rm(moving_path(id))
        {:error, move_error(app, message, to, back)}
      else
        :ok ->
          File.rm(moving_path(id))
          :ok
      end
    end
  end

  defp move_source(_id, _compose, _target, from) when from != nil, do: {:ok, Archive.folder(from)}

  defp move_source(id, compose, target, nil) do
    volume = Mounts.volume_at(compose, target)

    with {:ok, volumes} <- Client.list_volumes(project(id)) do
      case Enum.find(volumes, &(&1["Labels"]["com.docker.compose.volume"] == volume)) do
        nil -> {:error, "Docker has no files for #{target}"}
        %{"Name" => name} -> {:ok, Archive.volume(name)}
      end
    end
  end

  defp move_error(app, message, to, back) do
    copied =
      if Folders.empty?(to),
        do: "",
        else: " What was copied is still in #{to}, and can be deleted."

    case back do
      :ok ->
        "#{message}\n\n#{app.name} still uses its files in the old place.#{copied}"

      {:error, other} ->
        "#{message}\n\nIts files are still in the old place, but #{app.name} didn't start again: #{other}#{copied}"
    end
  end

  defp run_install(app, mounts, gpu?, progress, report) do
    path = app_dir(app.id)

    # What is left of an install that was interrupted. The app's data can be from
    # an earlier install, just like its volumes.
    Folder.delete_files(path)
    File.mkdir_p!(path)

    # Apps can be installed at the same time, and must not pick the same port
    variables =
      :global.trans({__MODULE__, self()}, fn ->
        # Data from an earlier install can still need what was chosen then
        variables = app |> variables() |> Map.merge(read_kept(app.id)) |> Map.merge(app.variables)
        App.write_private!(Path.join(path, ".env"), encode_variables(variables))
        variables
      end)

    write_compose!(app, mounts, gpu?, variables)

    downloading = %{progress | step: :downloading, percent: 0}
    report.(downloading)

    with :ok <- pull(app.id, variables, &report.(%{downloading | percent: &1})),
         :ok = report.(%{progress | step: :starting}),
         :ok <- compose(app.id, variables, ["up", "--detach", "--remove-orphans"]) do
      App.write_manifest!(app, path)
      File.rm(kept_path(app.id))
      File.rm(kept_folders_path(app.id))
      :ok
    else
      {:error, message} ->
        compose(app.id, variables, ["down", "--remove-orphans"])
        Folder.delete_files(path)
        {:error, message}
    end
  end

  defp write_compose!(app, mounts, gpu?, variables) do
    App.write_private!(
      compose_path(app.id),
      app |> App.compose() |> Environment.put(app, variables)
    )

    if app.original,
      do: App.write_private!(Path.join(app_dir(app.id), Folder.original()), app.original)

    if mounts != %{} do
      compose = File.read!(compose_path(app.id))
      File.write!(compose_path(app.id), Mounts.connect(compose, app.folders, mounts))
    end

    if gpu? do
      compose = File.read!(compose_path(app.id))
      File.write!(compose_path(app.id), GpuAccess.put(compose, true, Gpu.list()))
    end
  end

  defp run_update(installed, app, backup?, progress, report) do
    # The port and passwords stay, but newer versions can use more variables
    variables = Map.merge(variables(app), read_variables(app.id))
    previous = File.read!(compose_path(app.id))

    change = %{
      app: app,
      variables: variables,
      mounts: connected_folders(installed),
      gpu?: app.gpu != nil and GpuAccess.on?(previous),
      backup: if(backup?, do: :update)
    }

    with :ok <- validate_update_folders(installed, app),
         :ok <- run_change(installed, change, progress, report),
         do: remove_replaced_image(app, previous)
  end

  # It would start without its files
  defp validate_update_folders(installed, app) do
    case Map.keys(connected_data(installed)) -- data_paths(app) do
      [] -> :ok
      [path | _] -> {:error, "Version #{app.version} can't use your folder for #{path}"}
    end
  end

  defp run_edit(installed, app, backup?, progress, report) do
    change = %{
      app: app,
      variables: app.variables,
      mounts: %{},
      gpu?: false,
      backup: if(backup?, do: :edit)
    }

    run_change(installed, change, progress, report)
  end

  # Replaces an installed app by another version of it, or goes back.
  #
  # The app keeps running while the new version is downloaded. That is done from
  # another folder, so the app's own files are still those of the version it has
  # when they are backed up.
  defp run_change(installed, %{app: app, variables: variables} = change, progress, report) do
    images = Project.images(project(app.id))
    start? = not Project.stopped?(project(app.id))
    backup_report = &report.(progress |> Map.put(:percent, nil) |> Map.merge(&1))

    with :ok <- pull_new(app, variables, &report.(%{progress | percent: &1})),
         {:ok, backup} <- make_change_backup(installed, change.backup, backup_report) do
      previous = read_files(app_dir(app.id))

      # If Homeyard is stopped from here on, it goes back to the backup
      if start? and backup != nil,
        do: Backup.put_restoring(app.id, %{backup: backup.id, safety: nil, running: true})

      report.(%{progress | step: :restarting, percent: nil})

      result =
        rescue_errors(fn ->
          App.write_private!(Path.join(app_dir(app.id), ".env"), encode_variables(variables))
          write_compose!(app, change.mounts, change.gpu?, variables)

          with :ok <- compose(app.id, variables, up_args(start?)),
               :ok <- if(start?, do: check_started(app, variables), else: :ok),
               do: App.write_manifest!(app, app_dir(app.id))
        end)

      result =
        case result do
          :ok ->
            Backup.prune_automatic(app.id)

          {:error, message} ->
            Project.restore_images(images)
            undo_change(app.id, backup, previous, start?, message, backup_report)
        end

      Backup.delete_restoring(app.id)
      result
    else
      # The app wasn't touched yet, but its images can have lost their name
      {:error, message} ->
        Project.restore_images(images)
        {:error, message}
    end
  end

  defp make_change_backup(_app, nil, _report), do: {:ok, nil}
  defp make_change_backup(app, kind, report), do: make_backup(app, kind, false, report)

  defp up_args(start?),
    do: ["up", if(start?, do: "--detach", else: "--no-start"), "--remove-orphans"]

  defp pull_new(app, variables, report) do
    # The dot keeps it from being seen as an app
    path = Path.join(config(:data_dir), ".new-" <> app.id)
    File.rm_rf!(path)
    File.mkdir_p!(path)

    try do
      App.write_private!(Path.join(path, ".env"), encode_variables(variables))
      App.write_compose!(app, path)
      pull(path, project(app.id), variables, ["pull"], report)
    after
      File.rm_rf!(path)
    end
  end

  # The new version may have changed the data, which the old one can't always read
  defp undo_change(id, backup, previous, start?, message, report) do
    undone =
      rescue_errors(fn ->
        if start? and backup != nil do
          with :ok <- Backup.verify(backup), do: load_backup(backup, previous, true, report)
        else
          # It never ran, or there is no other data to go back to
          write_files!(app_dir(id), previous)
          compose(id, read_variables(id), up_args(start?))
        end
      end)

    case undone do
      :ok ->
        if backup, do: Backup.delete(backup)

        data =
          if start? and backup == nil,
            do: ", except for its data, as there was no backup",
            else: ""

        {:error, "#{message}\n\nHomeyard went back to how the app was before#{data}"}

      {:error, other} ->
        # Keeps the app in the list, where the backup can be restored
        File.mkdir_p!(app_dir(id))
        write_files!(app_dir(id), previous)
        kept = if backup, do: ". The backup from before this still has your data", else: ""
        {:error, "#{message}\n\nGoing back also failed: #{other}#{kept}"}
    end
  end

  defp check_started(app, variables) do
    command = Compose.command(app_dir(app.id), project(app.id))
    Project.check_started(project(app.id), &Compose.last_logs(command, variables, &1))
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
    app = find(list_installed(), id)

    with :ok <- compose(id, read_variables(id), args),
         :ok <- if(delete_data?, do: delete_volumes(id), else: :ok) do
      remove_images(id)

      if delete_data? do
        File.rm(kept_path(id))
        File.rm(kept_folders_path(id))
      else
        write_kept!(app)
      end

      if delete_data?,
        do: Folder.delete(app_dir(id)),
        else: Folder.delete_files(app_dir(id))
    end
  end

  # The dot keeps it from being seen as an app
  defp kept_path(id), do: Path.join(config(:data_dir), ".kept-" <> id)

  defp kept_folders_path(id), do: Path.join(config(:data_dir), ".folders-" <> id)

  defp moving_path(id), do: Path.join(config(:data_dir), ".moving-" <> id)

  defp read_kept(id), do: read_env_file(kept_path(id))

  defp write_kept!(%{source: :compose}), do: :ok

  defp write_kept!(app) do
    connected = connected_folders(app)
    folders = Map.new(data_paths(app), &{&1, connected[&1]})

    if folders == %{},
      do: File.rm(kept_folders_path(app.id)),
      else: File.write!(kept_folders_path(app.id), Jason.encode!(folders))

    kept = app.id |> read_variables() |> Environment.kept(variables(app))

    if kept == %{},
      do: File.rm(kept_path(app.id)),
      else: App.write_private!(kept_path(app.id), encode_variables(kept))

    :ok
  end

  @doc """
  Whether data of an earlier install was kept, with values that were chosen then.
  """
  @spec kept_values?(App.id()) :: boolean()
  def kept_values?(id), do: File.exists?(kept_path(id))

  # Docker keeps those that another container uses. One that wasn't downloaded for
  # the app, as its `pull_policy` says, may not be there to download again.
  defp remove_images(id) do
    case YamlElixir.read_from_file(compose_path(id)) do
      {:ok, %{"services" => %{} = services}} ->
        images =
          for {_name, %{"image" => image} = service} <- services,
              service["pull_policy"] in [nil, "always"],
              uniq: true,
              do: image

        Enum.each(images, &Compose.remove_image(app_dir(id), &1))

      _ ->
        :ok
    end
  end

  # Compose leaves those that the app doesn't use now, such as the one for a
  # folder that was connected later, or that was in the file before it was changed
  defp delete_volumes(id) do
    with {:ok, volumes} <- Client.list_volumes(project(id)) do
      Enum.reduce_while(volumes, :ok, fn volume, :ok ->
        case Client.delete_volume(volume["Name"]) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end
  end

  defp pull(id, variables, report),
    do: pull(app_dir(id), project(id), variables, ["pull"], report)

  defp pull(path, project, variables, args, report),
    do: path |> Compose.command(project) |> Compose.pull(variables, args, report)

  defp compose(id, variables, args),
    do: Compose.run(app_dir(id), project(id), variables, args)

  defp variables(%{source: :compose} = app), do: app.variables

  # The secrets are derived, so they still fit data that was kept earlier
  defp variables(app) do
    {uid, gid} = user()

    %{
      "APP_UID" => uid,
      "APP_GID" => gid,
      "APP_BIND" => access(),
      "APP_PORT" => to_string(if(app.host_network, do: app.port, else: free_port(app.port))),
      "APP_TIMEZONE" => Timezone.get(),
      "APP_PASSWORD" => app.id |> secret("password") |> binary_part(0, 24),
      "APP_SECRET" => secret(app.id, "secret")
    }
  end

  # Apps run as the same user as Homeyard, so they can use the same folders. But not
  # as root, which images aren't made for.
  defp user do
    with {uid, 0} when uid != "0\n" <- System.cmd("id", ["-u"]),
         {gid, 0} <- System.cmd("id", ["-g"]) do
      {String.trim(uid), String.trim(gid)}
    else
      _ -> {"1000", "1000"}
    end
  end

  defp encode_variables(variables),
    do: Enum.map(variables, fn {name, value} -> [name, "=", value, "\n"] end)

  defp read_variables(id), do: read_env(app_dir(id))

  defp read_env(path), do: read_env_file(Path.join(path, ".env"))

  defp read_env_file(path) do
    case File.read(path) do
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
    taken = ports_of_apps()

    Enum.find(preferred..65_535//1, preferred, fn port ->
      to_string(port) not in taken and available?(port)
    end)
  end

  # Also of those that are stopped now
  defp ports_of_apps do
    for path <- Path.wildcard(Path.join(config(:data_dir), "*/.env"), match_dot: true),
        port = read_variables(path |> Path.dirname() |> Path.basename())["APP_PORT"],
        do: port
  end

  defp available?(port) do
    {:ok, ip} = access() |> to_charlist() |> :inet.parse_address()

    listen(ip, port) == :ok
  end

  defp family(ip), do: if(tuple_size(ip) == 8, do: :inet6, else: :inet)

  defp listen(ip, port) do
    with {:ok, socket} <- :gen_tcp.listen(port, [family(ip), ip: ip, reuseaddr: true]),
         do: :gen_tcp.close(socket)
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
        App.write_private!(path, Base.encode16(:crypto.strong_rand_bytes(32)))
        File.read!(path)
    end
  end

  defp read_apps(dir), do: dir |> App.list() |> sort()

  defp sort(apps), do: Enum.sort_by(apps, &String.downcase(&1.name))

  defp find(apps, id), do: Enum.find(apps, &(&1.id == id))

  @doc false
  def app_dir(id), do: Path.join(config(:data_dir), id)

  defp compose_path(id), do: Path.join(app_dir(id), "docker-compose.yml")

  defp config(key), do: :homeyard |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(key)
end
