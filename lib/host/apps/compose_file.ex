defmodule Host.Apps.ComposeFile do
  @moduledoc """
  Reads a Compose file that the user pasted, before anything in it is run.

  Compose itself fills in the variables, as only that does it exactly right. What
  comes out is what is installed, with two changes: ports without an address get
  the one that is chosen for apps, and the containers get a name in Host.

  Anything that makes Compose read other files or download something is refused
  first. It would happen while the file is only being checked.
  """

  alias Host.Apps.Compose
  alias Host.Folders
  alias Host.Machine

  @max_size 200_000

  # Filled in by Host, just like for apps of the store
  @bind "APP_BIND"

  # The reader gets these wrong, unlike Compose. They could hide a setting from
  # the checks.
  @inline_anchor ~r/&[^\s,\[\]{}]+\s+(?:#.*\s+|!\S*\s+)*[\[{]/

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

  @type review :: %{
          compose: String.t(),
          image: String.t(),
          services: [%{name: String.t(), image: String.t()}],
          ports: [
            %{
              address: String.t() | nil,
              port: String.t(),
              target: integer(),
              protocol: String.t()
            }
          ],
          folders: [%{path: String.t(), read_only: boolean()}],
          volumes: [String.t()],
          containers: [String.t()],
          warnings: [String.t()]
        }

  @doc """
  Checks a file, and returns what it would do.

  The variables that it uses are also returned when it can't be used yet, as they
  may be what is missing.
  """
  @spec review(String.t(), Path.t(), String.t(), map(), map()) ::
          {:ok, review(), [variable()]} | {:error, String.t(), [variable()]}
  def review(text, dir, project, values, app) do
    with :ok <- validate_text(text),
         {:ok, raw} <- parse(text),
         :ok <- validate_raw(raw) do
      # Next to the apps, as Compose may have to be able to find it there
      path = Path.join(dir, ".check-#{System.unique_integer([:positive])}")
      File.mkdir_p!(path)
      File.chmod!(path, 0o700)

      try do
        File.write!(Path.join(path, "docker-compose.yml"), text)
        File.write!(Path.join(path, ".env"), Enum.map(values, &quote_variable/1))
        run(path, project, values, app)
      after
        File.rm_rf!(path)
      end
    else
      {:error, message} -> {:error, message, []}
    end
  end

  defp run(path, project, values, app) do
    with {:ok, variables} <- variables(path, project) do
      with {:ok, json} <-
             Compose.output(path, project, values, ["config", "--format", "json"]),
           {:ok, config} <- Jason.decode(json),
           :ok <- validate_config(config, path) do
        {:ok, describe(config, path, app), variables}
      else
        {:error, %Jason.DecodeError{}} -> {:error, "Compose gave an unexpected answer", variables}
        {:error, message} -> {:error, message, variables}
      end
    else
      {:error, message} -> {:error, message, []}
    end
  end

  defp variables(path, project) do
    with {:ok, json} <-
           Compose.output(path, project, %{}, ["config", "--variables", "--format", "json"]) do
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

  # For a service that has `env_file: .env`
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
        {:error, "The file includes other files, which Host doesn't have"}

      files != [] ->
        {:error,
         "The file needs other files, for #{Enum.join(files, ", ")}. Host doesn't have those"}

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
        {:error, "#{name} builds its own image, which Host can't do. Use an image that is ready"}

      match?(%{"extends" => %{"file" => _}}, service) ->
        {:error, "#{name} extends another file, which Host doesn't have"}

      Enum.any?(env_files, &(&1 not in [".env", "./.env"])) ->
        {:error,
         "#{name} reads its variables from a file that Host doesn't have. Use .env for that file, and fill in the variables here"}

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
          {:error, "#{name} builds its own image, which Host can't do"}

        not is_binary(service["image"]) ->
          {:error, "#{name} has no image"}

        outside ->
          {:error,
           "#{name} uses a folder outside its own, starting with ../. Write its whole path"}

        true ->
          :ok
      end
    end)
  end

  defp binds(service) do
    for %{"type" => "bind", "source" => source} <- List.wrap(service["volumes"]),
        do: Path.expand(source)
  end

  defp describe(config, path, app) do
    services = config["services"]
    main = main_service(services)

    changed =
      Map.new(services, fn {name, service} ->
        {name,
         service |> change_ports() |> change_folders(path) |> change_labels(name, main, app)}
      end)

    %{
      compose: Jason.encode!(%{config | "services" => changed}, pretty: true),
      image: services[main]["image"],
      services: for({name, service} <- services, do: %{name: name, image: service["image"]}),
      ports: Enum.flat_map(services, fn {_name, service} -> ports(service) end),
      folders:
        for {_name, service} <- changed,
            %{"type" => "bind"} = bind <- List.wrap(service["volumes"]),
            uniq: true do
          %{path: bind["source"], read_only: bind["read_only"] == true}
        end,
      volumes:
        for(
          {_key, volume} <- map(config["volumes"]),
          is_map(volume),
          volume["external"] != true,
          do: volume["name"] || ""
        ),
      containers:
        for({_name, %{"container_name" => container}} <- services, container, do: container),
      warnings:
        Enum.uniq(
          Enum.flat_map(services, &warnings(&1, path)) ++
            Enum.flat_map(map(config["volumes"]), &volume_warnings/1)
        )
    }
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
        name == main and app.logo -> %{"host.name" => app.name, "host.logo" => app.logo}
        name == main -> %{"host.name" => app.name}
        ports(service) != [] -> %{"host.name" => "#{app.name} (#{name})"}
        # Such as a database, which can't be opened
        true -> %{"host.name" => "#{app.name} (#{name})", "host.helper" => "true"}
      end

    labels = Map.new(labels, fn {key, value} -> {key, String.replace(value, "$", "$$")} end)
    Map.put(service, "labels", Map.merge(labels, map(service["labels"])))
  end

  defp warnings({name, service}, path) do
    List.flatten([
      if(service["privileged"], do: "#{name} has full control of this machine"),
      for source <- binds(service),
          Enum.any?(@docker_sockets, &(Machine.relative(&1, source) != nil)) do
        "#{name} can control Docker, and so this machine and all your apps"
      end,
      for %{"type" => "bind", "source" => source} = bind <- List.wrap(service["volumes"]) do
        folder_warning(name, Path.expand(source), bind["read_only"] == true, path)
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

  defp folder_warning(name, source, read_only?, path) do
    verb = if read_only?, do: "read", else: "read and change"

    cond do
      Machine.relative(source, path) != nil -> nil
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
