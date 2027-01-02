defmodule Homeyard.Apps.LinuxServer do
  @moduledoc """
  The apps in the store that are images of [LinuxServer.io](https://www.linuxserver.io).

  Their API describes every image. A copy of it is kept on disk and refreshed
  daily, so the store also works without a connection.

  The images are alike, so the Compose file is generated. Nothing in the data
  can make it do more than run one of their images with a volume for `/config`,
  and with folders that the user picks. Images that need more than that are left
  out.
  """
  use GenServer

  require Logger

  alias Homeyard.Apps
  alias Homeyard.Apps.App
  alias Homeyard.Apps.Mounts

  @refresh_after :timer.hours(24)
  @retry_after :timer.hours(1)
  # Also when the user asks for it, in seconds
  @refresh_at_most 10 * 60

  @common_env ~w(PUID PGID TZ)

  # These run a desktop with a terminal, for which they don't need a password
  # by default
  @desktop ~r/desktop gui|must be proxied/i

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @spec list() :: [App.t()]
  def list, do: GenServer.call(__MODULE__, :list)

  @doc """
  Downloads the list now, instead of once a day, and waits until that is done. One
  that was only just downloaded is used as it is.
  """
  @spec refresh() :: :ok | {:error, any()}
  def refresh, do: GenServer.call(__MODULE__, :refresh, :infinity)

  @impl true
  def init(nil) do
    apps =
      with {:ok, json} <- File.read(cache_path()),
           {:ok, apps} <- parse(json) do
        apps
      else
        _ -> []
      end

    state = %{apps: apps, task: nil, timer: nil, waiting: []}

    {:ok, if(config(:linuxserver_url), do: schedule(state, first_refresh(apps)), else: state)}
  end

  @impl true
  def handle_call(:list, _from, state), do: {:reply, state.apps, state}

  def handle_call(:refresh, from, state) do
    if config(:linuxserver_url) == nil or (state.apps != [] and age() < @refresh_at_most),
      do: {:reply, :ok, state},
      else: {:noreply, start_fetch(%{state | waiting: [from | state.waiting]})}
  end

  @impl true
  def handle_info(:refresh, state), do: {:noreply, start_fetch(state)}

  def handle_info({ref, result}, %{task: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    refreshed(result, %{state | task: nil})
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{task: %{ref: ref}} = state),
    do: refreshed({:error, reason}, %{state | task: nil})

  # Not done in this process, as the store would have to wait for it
  defp start_fetch(%{task: nil} = state),
    do: %{state | task: Task.Supervisor.async_nolink(Apps.TaskSupervisor, &fetch/0)}

  defp start_fetch(state), do: state

  defp schedule(state, time) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | timer: Process.send_after(self(), :refresh, time)}
  end

  defp reply(state, result) do
    for from <- state.waiting, do: GenServer.reply(from, result)
    %{state | waiting: []}
  end

  defp refreshed({:ok, apps}, state) do
    state = %{state | apps: apps} |> schedule(@refresh_after) |> reply(:ok)
    {:noreply, state, {:continue, :broadcast}}
  end

  defp refreshed({:error, reason}, state) do
    Logger.warning("Failed to refresh the apps of LinuxServer.io: #{inspect(reason)}")
    {:noreply, state |> schedule(@retry_after) |> reply({:error, reason})}
  end

  @impl true
  def handle_continue(:broadcast, state) do
    Apps.broadcast(:catalog_changed)
    {:noreply, state}
  end

  defp first_refresh([]), do: 0

  defp first_refresh(_apps), do: max(@refresh_after - :timer.seconds(age()), 0)

  # In seconds
  defp age, do: System.os_time(:second) - File.stat!(cache_path(), time: :posix).mtime

  defp fetch do
    # Not kept for the next time, as it can be dead by then
    request = Finch.build(:get, config(:linuxserver_url), [{"connection", "close"}])

    with {:ok, %{status: 200, body: json}} <-
           Finch.request(request, Homeyard.Finch, receive_timeout: 60_000),
         {:ok, apps} <- parse(json) do
      File.mkdir_p!(Path.dirname(cache_path()))
      File.write!(cache_path() <> ".new", json)
      File.rename!(cache_path() <> ".new", cache_path())
      {:ok, apps}
    else
      {:ok, %{status: status}} -> {:error, {:unexpected_status, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Reads the images from the API that can be installed as they are.
  """
  @spec parse(String.t()) :: {:ok, [App.t()]} | {:error, any()}
  def parse(json) do
    with {:ok, %{"data" => %{"repositories" => %{"linuxserver" => [_ | _] = images}}}} <-
           Jason.decode(json) do
      extra = YamlElixir.read_from_file!(Application.app_dir(:homeyard, "priv/linuxserver.yml"))

      {:ok,
       for image <- images,
           image["name"] not in extra["exclude"],
           app = to_app(image, extra["apps"][image["name"]] || %{}) do
         app
       end}
    else
      {:ok, _other} -> {:error, :unexpected_response}
      {:error, reason} -> {:error, reason}
    end
  end

  # Returns `nil` for an image that can't be installed
  defp to_app(%{"name" => name, "version" => version, "config" => config} = image, extra)
       when is_binary(name) and is_binary(version) and is_map(config) do
    web_port = web_port(config, extra["https"] == true)

    if web_port && valid_image?(name, version) && image["deprecated"] != true &&
         supported_architecture?(image) && simple?(config, extra) do
      desktop? = Enum.any?(list(config, "ports"), &(to_string(&1["desc"]) =~ @desktop))

      # Some have brackets left from a link
      description =
        String.replace(to_string(image["description"]), ~r/\[([^\]]+)\]/, "\\1")

      app = %App{
        id: String.replace(name, ~r/[^a-z0-9-]/, "-"),
        name: extra["name"] || title(name),
        version: version,
        tagline: tagline(description, name),
        port: host_port(web_port),
        source: :linuxserver,
        categories: categories(image, desktop?),
        description: if(more_than_a_sentence?(description), do: description),
        website: https(image["project_url"]),
        setup_url: https(config["application_setup"]),
        logo: if(extra["logo"] != false, do: https(image["project_logo"])),
        note: extra["note"],
        changes_url: changes_url(image),
        major_steps: extra["major_steps"] == true,
        folders: folders(config),
        gpu: gpu(config, extra),
        environment: variables(config, desktop?, extra),
        login: login(extra["login"], desktop?)
      }

      %{app | compose: compose(app, image, web_port, desktop?, extra)}
    end
  end

  defp to_app(_image, _extra), do: nil

  # These end up in the name of the image that is run
  defp valid_image?(name, version),
    do: name =~ ~r/\A[a-z0-9][a-z0-9._-]*\z/ and version =~ ~r/\A\w[\w.-]{0,127}\z/

  defp supported_architecture?(image) do
    arch = if to_string(:erlang.system_info(:system_architecture)) =~ "aarch64", do: "arm64"
    Enum.any?(list(image, "architectures"), &(&1["arch"] == (arch || "x86_64")))
  end

  defp simple?(config, extra) do
    known_env = @common_env ++ Map.keys(extra["env"] || %{})

    config["privileged"] != true and is_nil(config["networking"]) and
      (is_nil(config["hostname"]) or config["hostname"]["optional"] == true) and
      Enum.all?(~w(caps devices security_opt), &(required(config, &1) == [])) and
      Enum.all?(required(config, "volumes"), &(&1["path"] == "/config" or user_folder?(&1))) and
      Enum.all?(required(config, "env_vars"), &(&1["name"] in known_env))
  end

  # What a port is for is only in its description
  defp web_port(config, https?) do
    Enum.find(required(config, "ports"), fn port ->
      desc = to_string(port["desc"])

      to_string(port["internal"]) =~ ~r/\A\d+\z/ and desc =~ ~r/web|http|gui/i and
        (https? or not (desc =~ ~r/https/i or to_string(port["internal"]) == "443"))
    end)
  end

  defp host_port(web_port) do
    case Integer.parse(to_string(web_port["external"])) do
      {port, ""} when port in 1024..65_535 -> port
      _ -> 8080
    end
  end

  defp folders(config) do
    for volume <- list(config, "volumes"),
        user_folder?(volume),
        {:ok, folder} <- [Mounts.folder(volume["path"])],
        do: folder
  end

  # Their data doesn't say so for each that can use one
  defp gpu(config, extra) do
    if extra["gpu"] == true or Enum.any?(list(config, "devices"), &(&1["path"] == "/dev/dri")),
      do: "Some of its work is faster with it. You may also have to turn it on in the app itself."
  end

  # Their examples have such a path for folders that are up to the user. Others
  # are part of the system, such as the socket of Docker.
  defp user_folder?(%{"path" => path, "host_path" => "/path/to/" <> _}) when path != "/config",
    do: to_string(path) =~ ~r{\A(/[\w.-]+)+(:ro)?\z}

  defp user_folder?(_volume), do: false

  # Their data has an example for each, which often isn't what is used without it.
  # It doesn't say which are secret, so that can only be seen by the name.
  defp variables(config, desktop?, extra) do
    own =
      if desktop?,
        do: %{
          "CUSTOM_USER" => %{"description" => "The username to sign in with.", "username" => true},
          "PASSWORD" => %{"description" => "The password to sign in with.", "secret" => true}
        },
        else: %{}

    theirs =
      for %{"name" => name} = variable <- list(config, "env_vars"),
          is_binary(name) and name =~ ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/,
          name not in @common_env,
          into: %{} do
        secret? = name =~ ~r/PASS|SECRET|TOKEN|HASH|KEY(_|\z)/i
        example = to_string(variable["value"])

        about = %{
          "description" => plain(variable["desc"]),
          "secret" => secret?,
          "example" => if(example != "" and not secret?, do: example)
        }

        {name, about}
      end

    managed = Map.new(extra["managed"] || %{}, fn {name, why} -> {name, %{"managed" => why}} end)
    username = if name = extra["username"], do: %{name => %{"username" => true}}, else: %{}

    Enum.reduce([theirs, managed, username], own, fn more, variables ->
      Map.merge(variables, more, fn _name, a, b -> Map.merge(a, b) end)
    end)
  end

  # Without the marks of Markdown
  defp plain(text) do
    text
    |> to_string()
    |> String.replace(~r/\[([^\]]+)\]\([^)]*\)/, "\\1")
    |> String.replace(["`", "**"], "")
    |> String.trim()
  end

  defp compose(app, image, web_port, desktop?, extra) do
    port = extra["web_port"] || to_string(web_port["internal"])

    # What the app can't do without is kept in volumes, until a folder is picked
    folders =
      for volume <- required(image["config"], "volumes"),
          do: String.replace_suffix(volume["path"], ":ro", "")

    config? = Enum.any?(list(image["config"], "volumes"), &(&1["path"] == "/config"))
    folders = if config?, do: Enum.uniq(["/config" | folders]), else: folders

    labels = %{"homeyard.name" => app.name, "homeyard.web_port" => port}

    labels =
      if app.logo, do: Map.put(labels, "homeyard.logo", escape(app.logo)), else: labels

    labels = if extra["https"], do: Map.put(labels, "homeyard.scheme", "https"), else: labels

    env =
      %{"PUID" => "${APP_UID}", "PGID" => "${APP_GID}", "TZ" => "${APP_TIMEZONE}"}
      |> Map.merge(
        if desktop?, do: %{"CUSTOM_USER" => "admin", "PASSWORD" => "${APP_PASSWORD}"}, else: %{}
      )
      |> Map.merge(extra["env"] || %{})

    server =
      %{
        image: "lscr.io/linuxserver/#{image["name"]}:#{image["version"]}",
        restart: "unless-stopped",
        environment: env,
        volumes: Enum.map(folders, &"#{Mounts.volume(&1)}:#{&1}"),
        ports: ["${APP_BIND}:${APP_PORT}:#{port}"],
        labels: labels
      }
      |> then(&if desktop?, do: Map.put(&1, :shm_size, "1gb"), else: &1)

    volumes = Map.new(folders, &{Mounts.volume(&1), %{}})

    # Compose reads YAML, which JSON is a part of
    Jason.encode!(%{services: %{server: server}, volumes: volumes}, pretty: true)
  end

  # Compose would replace it by a variable
  defp escape(text), do: String.replace(text, "$", "$$")

  defp login(nil, true), do: %{username: "admin", password: "${APP_PASSWORD}"}
  defp login(nil, false), do: nil
  defp login(login, _desktop?), do: %{username: login["username"], password: login["password"]}

  defp categories(image, desktop?) do
    categories =
      image["category"]
      |> to_string()
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)

    if desktop?, do: [App.desktop_category() | categories], else: categories
  end

  defp title(name),
    do: name |> String.split("-") |> Enum.map_join(" ", &String.capitalize/1)

  # The first sentence, without the name that is already shown above it
  defp tagline(description, name) do
    sentence =
      description
      |> sentences()
      |> hd()
      |> String.replace(
        ~r/\A#{Regex.escape(name)}( \([^)]*\))?( -( is| are)?| is| are) (an? |the )?/i,
        ""
      )
      |> String.trim()
      |> String.trim_trailing(".")

    case String.split_at(sentence, 1) do
      {"", ""} -> title(name)
      {first, rest} -> String.upcase(first) <> rest
    end
  end

  # Otherwise the tagline already says it all
  defp more_than_a_sentence?(description), do: length(sentences(String.trim(description))) > 1

  defp sentences(text), do: String.split(text, ~r/(?<=[.!?])\s|\n/, parts: 2)

  defp changes_url(image) do
    if url = https(image["github_url"]), do: String.trim_trailing(url, "/") <> "/releases"
  end

  defp https("https://" <> _ = url), do: url
  defp https(_url), do: nil

  defp required(config, key), do: Enum.reject(list(config, key), &(&1["optional"] == true))

  defp list(map, key), do: Enum.filter(List.wrap(map[key]), &is_map/1)

  defp cache_path,
    do: config(:linuxserver_cache) || Path.join(config(:data_dir), ".linuxserver.json")

  defp config(key), do: Application.fetch_env!(:homeyard, Apps)[key]
end
