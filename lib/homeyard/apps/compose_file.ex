defmodule Homeyard.Apps.ComposeFile do
  @moduledoc """
  Reads a Compose file that the user pasted, before anything in it is run.

  Compose itself fills in the variables, as only that does it exactly right. What
  comes out is what is installed, with two changes: ports without an address get
  the one that is chosen for apps, and the containers get a name in Homeyard.

  Anything that makes Compose read other files or download something is refused
  first. It would happen while the file is only being checked.
  """

  alias Homeyard.Apps.Compose
  alias Homeyard.Folders
  alias Homeyard.Machine

  @max_size 200_000

  # Filled in by Homeyard, just like for apps of the store
  @bind "APP_BIND"

  # The reader gets these wrong, unlike Compose. They could hide a setting from
  # the checks.
  @inline_anchor ~r/&[^\s,\[\]{}]+\s+(?:#.*\s+|!\S*\s+)*[\[{]/

  @file_types ~w(.conf .cfg .ini .json .yml .yaml .toml .xml .properties .sh .sql .crt .pem .key
                 .html .js .py .lua .txt)

  @docker_sockets ["/var/run/docker.sock", "/run/docker.sock"]
  @harmless ["/etc/localtime", "/etc/timezone", "/etc/machine-id"]

  # Those that let a container out, or change the network of the machine
  @capabilities %{
    "ALL" => "has every permission on this machine",
    "SYS_ADMIN" => "can change the system of this machine",
    "SYS_MODULE" => "can change the system of this machine",
    "SYS_PTRACE" => "can look inside other programs",
    "SYS_RAWIO" => "can write to the disks of this machine directly",
    "NET_ADMIN" => "can change network settings"
  }

  @type variable :: %{name: String.t(), default: String.t(), required: boolean()}

  @typedoc """
  The folders that the user picked, by the folder in the file, or by
  `volume:name` for a Docker volume.
  """
  @type choices :: %{String.t() => Path.t()}

  @typedoc """
  The ports of this machine that the user picked, by the port in the file, such
  as `web/80/tcp`.
  """
  @type port_choices :: %{String.t() => String.t()}

  @type review :: %{
          compose: String.t(),
          image: String.t(),
          services: [%{name: String.t(), image: String.t()}],
          ports: [
            %{
              key: String.t(),
              service: String.t(),
              address: String.t() | nil,
              port: String.t(),
              original: String.t(),
              chosen: String.t() | nil,
              target: integer(),
              protocol: String.t(),
              problem: String.t() | nil
            }
          ],
          folders: [
            %{
              key: String.t(),
              chosen: Path.t() | nil,
              read_only: boolean(),
              kind: :own | :folder | :system,
              changeable: boolean(),
              missing: boolean()
            }
          ],
          volumes: [
            %{key: String.t(), chosen: Path.t() | nil, name: String.t(), changeable: boolean()}
          ],
          chosen: choices(),
          chosen_ports: port_choices(),
          containers: [String.t()],
          warnings: [String.t()]
        }

  @doc """
  Checks a file, and returns what it would do.

  The variables that it uses are also returned when it can't be used yet, as they
  may be what is missing.
  """
  @spec review(String.t(), Path.t(), String.t(), map(), map(), %{
          folders: choices(),
          ports: port_choices()
        }) ::
          {:ok, review(), [variable()]} | {:error, String.t(), [variable()]}
  def review(text, dir, project, values, app, choices) do
    with :ok <- validate_text(text),
         {:ok, raw} <- parse(text),
         :ok <- validate_raw(raw) do
      # Next to the apps, as Compose may have to be able to find it there
      path = Path.join(dir, ".check-#{System.unique_integer([:positive])}")
      File.mkdir_p!(path)
      File.chmod!(path, 0o700)

      try do
        File.write!(Path.join(path, "docker-compose.yml"), text)
        File.write!(Path.join(path, ".env"), format_variables(values))
        run(path, project, values, app, choices)
      after
        File.rm_rf!(path)
      end
    else
      {:error, message} -> {:error, message, []}
    end
  end

  defp run(path, project, values, app, choices) do
    with {:ok, variables} <- variables(path, project) do
      with {:ok, json} <-
             output(path, project, values, ["config", "--format", "json"]),
           {:ok, config} <- Jason.decode(json),
           :ok <- validate_config(config, path),
           {:ok, review} <- describe(config, path, app, choices) do
        {:ok, review, variables}
      else
        {:error, %Jason.DecodeError{}} -> {:error, "Compose gave an unexpected answer", variables}
        {:error, message} -> {:error, message, variables}
      end
    else
      {:error, message} -> {:error, message, []}
    end
  end

  defp output(path, project, values, args) do
    file = Path.join(path, "docker-compose.yml")
    command = %{cd: path, options: ["--project-name", project, "--file", file]}

    with {:error, message} <- Compose.output(command, values, args, Path.join(path, ".errors")),
         do: {:error, String.replace(message, file, "the file")}
  end

  defp variables(path, project) do
    with {:ok, json} <-
           output(path, project, %{}, ["config", "--variables", "--format", "json"]) do
      case Jason.decode(json) do
        {:ok, variables} when is_map(variables) ->
          {:ok,
           for {name, variable} <- Enum.sort(variables),
               name != @bind and not Compose.own_variable?(name) do
             %{
               name: name,
               default: variable["DefaultValue"] || "",
               required: variable["Required"] == true
             }
           end}

        _ ->
          {:ok, []}
      end
    end
  end

  @doc """
  Reads variables that are written like in an `.env` file.
  """
  @spec parse_variables(String.t()) :: map()
  def parse_variables(text) do
    for line <- String.split(text, ~r/\R/),
        line = line |> String.trim() |> String.replace_prefix("export ", ""),
        not String.starts_with?(line, "#"),
        [name, value] <- [String.split(line, "=", parts: 2)],
        name = String.trim(name),
        name =~ ~r/\A[A-Za-z_]\w*\z/,
        into: %{},
        do: {name, value |> String.trim() |> unquote_value()}
  end

  defp unquote_value(value) do
    case Regex.run(~r/\A(?:'([^']*)'|"((?:[^"\\]|\\.)*)")(?:\s+#.*)?\z/, value) do
      [_, single] -> single
      [_, "", double] -> Regex.replace(~r/\\(.)/, double, "\\1")
      nil -> value |> String.replace(~r/(^|\s+)#.*\z/, "")
    end
  end

  @doc """
  Writes variables like in an `.env` file, for `parse_variables/1` and Compose.
  """
  @spec format_variables(map()) :: String.t()
  def format_variables(variables),
    do: variables |> Enum.sort() |> Enum.map(&quote_variable/1) |> IO.iodata_to_binary()

  defp quote_variable({name, value}) when value == "", do: [name, "=\n"]

  defp quote_variable({name, value}) do
    if String.contains?(value, "'"),
      do: [name, "=\"", Regex.replace(~r/[\\"$]/, value, "\\\\\\0"), "\"\n"],
      else: [name, "='", value, "'\n"]
  end

  defp validate_text(text) do
    cond do
      String.trim(text) == "" ->
        {:error, "Paste a Compose file"}

      not String.valid?(text) ->
        {:error, "The file isn't text"}

      byte_size(text) > @max_size ->
        {:error, "The file is too large"}

      text =~ @inline_anchor ->
        {:error, "Write what is shared with & on lines of its own, without { or ["}

      true ->
        :ok
    end
  end

  defp parse(text) do
    case YamlElixir.read_from_string(text) do
      {:ok, %{"services" => services} = raw} when is_map(services) and services != %{} ->
        if Enum.all?(services, fn {_name, service} -> is_map(service) end),
          do: {:ok, raw},
          else: {:error, "A service in this file has no settings"}

      {:ok, _other} ->
        {:error, "This isn't a Compose file, as it has no services"}

      {:error, error} ->
        {:error, "The file can't be read: #{Exception.message(error)}"}
    end
  end

  defp validate_raw(raw) do
    files =
      for key <- ["secrets", "configs"], {name, %{"file" => _}} <- map(raw[key]), do: name

    cond do
      Map.has_key?(raw, "include") ->
        {:error, "The file includes other files, which Homeyard doesn't have"}

      files != [] ->
        {:error,
         "The file needs other files, for #{Enum.join(files, ", ")}. Homeyard doesn't have those"}

      true ->
        each(raw["services"], fn {name, service} ->
          validate_raw_service(name, merged(service))
        end)
    end
  end

  defp validate_raw_service(name, service) do
    env_files = service["env_file"] |> List.wrap() |> Enum.map(&path/1)

    cond do
      Map.has_key?(service, "build") ->
        {:error,
         "#{name} builds its own image, which Homeyard can't do. Use an image that is ready"}

      match?(%{"extends" => %{"file" => _}}, service) ->
        {:error, "#{name} extends another file, which Homeyard doesn't have"}

      Enum.any?(env_files, &(&1 not in [".env", "./.env"])) ->
        {:error,
         "#{name} reads its variables from a file that Homeyard doesn't have. Use .env for that file, and fill in the variables here"}

      Machine.container?() and
          Enum.any?(List.wrap(service["volumes"]), &String.starts_with?(path(&1), "~")) ->
        {:error, "Write the whole path instead of ~ for the folders of #{name}"}

      true ->
        :ok
    end
  end

  defp path(%{"path" => path}) when is_binary(path), do: path
  defp path(%{"source" => path}) when is_binary(path), do: path
  defp path(path) when is_binary(path), do: path
  defp path(_other), do: ""

  # The reader leaves these for what uses them
  defp merged(%{"<<" => shared} = map) do
    shared
    |> List.wrap()
    |> Enum.filter(&is_map/1)
    |> Enum.reverse()
    |> Enum.reduce(%{}, &Map.merge(&2, merged(&1)))
    |> Map.merge(Map.delete(map, "<<"))
  end

  defp merged(map), do: map

  defp validate_config(config, path) do
    apps = Path.dirname(path)

    each(config["services"], fn {name, service} ->
      outside =
        Enum.find(binds(service), fn source ->
          Machine.relative(source, apps) != nil and Machine.relative(source, path) == nil
        end)

      cond do
        service["build"] ->
          {:error, "#{name} builds its own image, which Homeyard can't do"}

        not is_binary(service["image"]) ->
          {:error, "#{name} has no image"}

        outside ->
          {:error,
           "#{name} uses a folder outside its own, starting with ../. Write its whole path"}

        file = needed_file(service, path) ->
          {:error, "#{name} needs the file #{file}, which Homeyard doesn't have"}

        true ->
          :ok
      end
    end)
  end

  # Docker would make an empty folder instead
  defp needed_file(service, path) do
    Enum.find_value(List.wrap(service["volumes"]), fn
      %{"type" => "bind", "source" => source, "target" => target} ->
        parts = Machine.relative(source, path)

        if parts not in [nil, [], [".env"]] and
             (Path.extname(target) in @file_types or Path.basename(target) == "Caddyfile"),
           do: "./" <> Path.join(parts)

      _ ->
        nil
    end)
  end

  # Those outside of the app's own folder, once that is written as `./`
  defp binds(service) do
    for %{"type" => "bind", "source" => "/" <> _ = source} <- List.wrap(service["volumes"]),
        do: source |> unescape() |> Path.expand()
  end

  defp describe(config, path, app, choices) do
    main = main_service(config["services"])

    services =
      Map.new(config["services"], fn {name, service} ->
        {name,
         service |> change_ports() |> change_folders(path) |> change_labels(name, main, app)}
      end)

    {services, ports} = connect_ports(services, choices.ports)
    folders = folders(services)
    volumes = volumes(config["volumes"], services)

    with {:ok, chosen} <- validate_choices(choices.folders, folders ++ volumes) do
      services =
        Map.new(services, fn {name, service} -> {name, connect(service, chosen)} end)

      # A volume that nothing uses anymore would still be created
      kept = Map.drop(map(config["volumes"]), for("volume:" <> key <- Map.keys(chosen), do: key))
      config = Map.merge(config, %{"services" => services, "volumes" => kept})

      {:ok,
       %{
         compose: Jason.encode!(config, pretty: true),
         image: services[main]["image"],
         services: for({name, service} <- services, do: %{name: name, image: service["image"]}),
         ports: ports,
         chosen_ports:
           for(%{chosen: port, key: key} when port != nil <- ports, into: %{}, do: {key, port}),
         folders: Enum.map(folders, &Map.put(&1, :chosen, chosen[&1.key])),
         volumes: Enum.map(volumes, &Map.put(&1, :chosen, chosen[&1.key])),
         chosen: chosen,
         containers:
           for({_name, %{"container_name" => container}} <- services, container, do: container),
         warnings:
           Enum.uniq(
             Enum.flat_map(services, &warnings/1) ++ Enum.flat_map(kept, &volume_warnings/1)
           )
       }}
    end
  end

  defp folders(services) do
    binds =
      for {_name, service} <- services,
          %{"type" => "bind", "source" => source} = bind <- List.wrap(service["volumes"]),
          do: {unescape(source), bind["read_only"] == true}

    for {path, uses} <- Enum.group_by(binds, &elem(&1, 0), &elem(&1, 1)) do
      kind = folder_kind(path)

      %{
        key: path,
        read_only: Enum.all?(uses),
        kind: kind,
        changeable: kind != :system,
        missing: kind == :folder and missing?(path)
      }
    end
  end

  # An app needs a file, or a part of the system, exactly where it is
  defp folder_kind("." <> _), do: :own

  defp folder_kind(path) do
    if Folders.system?(path) or match?({:ok, %{type: type}} when type != :directory, stat(path)),
      do: :system,
      else: :folder
  end

  defp missing?(path), do: stat(path) == {:error, :enoent}

  defp stat(path) do
    with {:ok, local} <- Machine.local(path), do: File.stat(local)
  end

  defp volumes(volumes, services) do
    mounts =
      for {_name, service} <- services,
          %{"type" => "volume", "source" => key} = mount <- List.wrap(service["volumes"]),
          do: {key, mount}

    for {key, volume} <- map(volumes), is_map(volume), volume["external"] != true do
      # A part of a volume, or one with settings, isn't the same as a folder
      plain? =
        not Map.has_key?(volume, "driver_opts") and
          Enum.all?(mounts, fn {used, mount} -> used != key or not subpath?(mount) end)

      used? = List.keymember?(mounts, key, 0)
      %{key: "volume:#{key}", name: volume["name"] || key, changeable: plain? and used?}
    end
  end

  defp subpath?(mount), do: Map.has_key?(map(mount["volume"]), "subpath")

  # The others are for something that isn't in the file anymore
  defp validate_choices(choices, places) do
    changeable = for %{changeable: true, key: key} <- places, do: key

    choices
    |> Map.take(changeable)
    |> Enum.reduce_while({:ok, %{}}, fn {key, path}, {:ok, chosen} ->
      case Folders.validate(path) do
        {:ok, real} -> {:cont, {:ok, Map.put(chosen, key, real)}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  defp connect(%{"volumes" => volumes} = service, chosen) when is_list(volumes) do
    volumes =
      Enum.map(volumes, fn
        %{"type" => type, "source" => source} = mount when type in ["bind", "volume"] ->
          key = if type == "volume", do: "volume:#{source}", else: unescape(source)

          case chosen[key] do
            nil ->
              mount

            folder ->
              mount
              |> Map.delete("volume")
              |> Map.merge(%{
                "type" => "bind",
                "source" => String.replace(folder, "$", "$$"),
                # Fail instead of writing to an empty folder, such as when a disk is missing
                "bind" => Map.put(map(mount["bind"]), "create_host_path", false)
              })
          end

        mount ->
          mount
      end)

    %{service | "volumes" => volumes}
  end

  defp connect(service, _chosen), do: service

  defp unescape(text), do: String.replace(text, "$$", "$")

  defp connect_ports(services, choices) do
    connected =
      for {name, service} <- Enum.sort(services) do
        {changed, shown} =
          service["ports"]
          |> List.wrap()
          |> with_keys(name)
          |> Enum.map(&connect_port(&1, name, choices))
          |> Enum.unzip()

        service = if changed == [], do: service, else: Map.put(service, "ports", changed)
        {{name, service}, shown}
      end

    {Map.new(connected, &elem(&1, 0)), Enum.flat_map(connected, &elem(&1, 1))}
  end

  # The same port can be published more than once
  defp with_keys(ports, name) do
    {ports, _seen} =
      Enum.map_reduce(ports, %{}, fn port, seen ->
        key = "#{name}/#{port["target"]}/#{port["protocol"] || "tcp"}"
        count = Map.get(seen, key, 0) + 1
        {{if(count == 1, do: key, else: "#{key}/#{count}"), port}, Map.put(seen, key, count)}
      end)

    ports
  end

  defp connect_port({key, port}, name, choices) do
    original = to_string(port["published"])
    chosen = if choices[key] not in [nil, "", original], do: choices[key]
    valid? = chosen == nil or port_number(chosen) != nil
    used = if chosen && valid?, do: to_string(port_number(chosen)), else: original

    shown = %{
      key: key,
      service: name,
      # Without the one that Homeyard fills in
      address: if(port["host_ip"] != "${#{@bind}}", do: port["host_ip"]),
      port: used,
      original: original,
      chosen: chosen,
      target: port["target"],
      protocol: port["protocol"] || "tcp",
      problem: if(not valid?, do: "Use a number from 1 to 65535")
    }

    {if(used == "", do: port, else: Map.put(port, "published", used)), shown}
  end

  @doc """
  Reads the number of a port.
  """
  @spec port_number(String.t()) :: :inet.port_number() | nil
  def port_number(text) do
    case Integer.parse(String.trim(text)) do
      {port, ""} when port in 1..65_535 -> port
      _ -> nil
    end
  end

  # The one with a web page is most likely what the user opens
  defp main_service(services) do
    names = services |> Map.keys() |> Enum.sort()
    Enum.find(names, hd(names), &(ports(services[&1]) != []))
  end

  defp ports(service) do
    for %{"target" => target} = port <- List.wrap(service["ports"]) do
      %{
        address: port["host_ip"],
        port: port["published"] || "",
        target: target,
        protocol: port["protocol"] || "tcp"
      }
    end
  end

  defp change_ports(%{"ports" => ports} = service) when is_list(ports),
    do: %{service | "ports" => Enum.map(ports, &Map.put_new(&1, "host_ip", "${#{@bind}}"))}

  defp change_ports(service), do: service

  # The folder it was checked in isn't the one it is installed in
  defp change_folders(%{"volumes" => volumes} = service, path) when is_list(volumes) do
    volumes =
      Enum.map(volumes, fn
        %{"type" => "bind", "source" => source} = bind ->
          case Machine.relative(source, path) do
            nil -> bind
            [] -> %{bind | "source" => "."}
            parts -> %{bind | "source" => "./" <> Path.join(parts)}
          end

        volume ->
          volume
      end)

    %{service | "volumes" => volumes}
  end

  defp change_folders(service, _path), do: service

  defp change_labels(service, name, main, app) do
    labels =
      cond do
        name == main and app.logo -> %{"homeyard.name" => app.name, "homeyard.logo" => app.logo}
        name == main -> %{"homeyard.name" => app.name}
        ports(service) != [] -> %{"homeyard.name" => "#{app.name} (#{name})"}
        # Such as a database, which can't be opened
        true -> %{"homeyard.name" => "#{app.name} (#{name})", "homeyard.helper" => "true"}
      end

    labels = Map.new(labels, fn {key, value} -> {key, String.replace(value, "$", "$$")} end)
    Map.put(service, "labels", Map.merge(labels, map(service["labels"])))
  end

  defp warnings({name, service}) do
    List.flatten([
      if(service["privileged"], do: "#{name} has full control of this machine"),
      for source <- binds(service),
          Enum.any?(@docker_sockets, &(Machine.relative(&1, source) != nil)) do
        "#{name} can control Docker, and so this machine and all your apps"
      end,
      for %{"type" => "bind", "source" => "/" <> _ = source} = bind <-
            List.wrap(service["volumes"]) do
        folder_warning(name, source |> unescape() |> Path.expand(), bind["read_only"] == true)
      end,
      if(service["network_mode"] == "host",
        do:
          "#{name} uses the network of this machine directly. Its ports are open to every device that can reach this machine"
      ),
      for key <- ["pid", "ipc", "userns_mode"], service[key] == "host" do
        "#{name} isn't separated from the programs on this machine"
      end,
      for capability <- List.wrap(service["cap_add"]),
          text = @capabilities[capability |> String.upcase() |> String.replace_prefix("CAP_", "")] do
        "#{name} #{text}"
      end,
      for device <- List.wrap(service["devices"]) do
        "#{name} uses the device #{if is_map(device), do: device["source"], else: device}"
      end,
      for option <- List.wrap(service["security_opt"]), option =~ "unconfined" do
        "#{name} turns off a protection of Docker"
      end,
      for %{address: address, port: port} <- ports(service),
          address in ["0.0.0.0", "::"] do
        "#{name} opens port #{port} to your whole network, whatever you chose for app access"
      end
    ])
    |> Enum.reject(&is_nil/1)
  end

  defp volume_warnings({_key, %{"external" => true} = volume}),
    do: ["It uses the volume #{volume["name"]} of something else, which isn't in its backups"]

  # A volume can be another name for any folder
  defp volume_warnings({key, %{"driver_opts" => %{"device" => device}}}),
    do: ["The volume #{key} is #{device}, instead of a place of its own"]

  defp volume_warnings(_volume), do: []

  defp folder_warning(name, source, read_only?) do
    verb = if read_only?, do: "read", else: "read and change"

    cond do
      source in @harmless -> nil
      Enum.any?(@docker_sockets, &(Machine.relative(&1, source) != nil)) and source != "/" -> nil
      Folders.safe?(source) -> nil
      true -> "#{name} can #{verb} #{source}, which has files of the system or hidden files"
    end
  end

  defp map(map) when is_map(map), do: map
  defp map(_other), do: %{}

  defp each(items, fun) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case fun.(item) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end
end
