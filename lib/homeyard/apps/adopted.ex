defmodule Homeyard.Apps.Adopted do
  @moduledoc """
  Compose projects that were started without Homeyard.

  Their files stay where they are, and are read again every time, as others can
  change them. Homeyard only keeps a manifest that says where they are. Docker knows
  that from the labels of the containers.

  Compose recreates a container when its settings aren't the ones it was started
  with. So nothing restarts as long as the files are used as they were.

  When Homeyard runs in a container it can see the files at another path than Docker.
  Compose then reads them there first. The folders in the result are converted
  to those of the machine, before it is used.
  """

  require Logger

  alias Homeyard.Apps
  alias Homeyard.Apps.App
  alias Homeyard.Apps.Compose
  alias Homeyard.Apps.Operation
  alias Homeyard.Apps.Project
  alias Homeyard.Containers
  alias Homeyard.Containers.Container
  alias Homeyard.Docker.Client
  alias Homeyard.Machine

  # What the files were before a change that isn't finished
  @undo "undo.json"

  @type project :: %{
          name: String.t(),
          dir: Path.t() | nil,
          files: [Path.t()],
          env_files: [Path.t()],
          services: [%{name: String.t(), image: String.t()}],
          problem: String.t() | nil
        }

  @type file :: %{path: Path.t(), text: String.t()}

  @doc """
  The Compose projects that Homeyard doesn't manage, among containers.
  """
  @spec list_projects([Container.t()]) :: [project()]
  def list_projects(containers) do
    known = MapSet.new(Apps.list_installed() ++ Apps.list_adopted(), &Apps.project/1)
    own = Enum.find(containers, &Machine.own_container?(&1.id))

    containers
    |> Enum.group_by(& &1.compose_project)
    |> Enum.reject(fn {name, _containers} ->
      name == nil or name in known or (own != nil and name == own.compose_project)
    end)
    |> Enum.map(fn {name, containers} -> project(name, containers) end)
    |> Enum.sort_by(& &1.name)
  end

  defp project(name, containers) do
    # One that was started again with other files has the current ones
    newest = Enum.max_by(containers, &(&1.raw["Created"] || 0))

    project = %{
      name: name,
      dir: Project.label(newest, "project.working_dir"),
      files: paths(Project.label(newest, "project.config_files")),
      env_files: paths(Project.label(newest, "project.environment_file")),
      services:
        containers
        |> Enum.map(&%{name: Project.label(&1, "service"), image: &1.image})
        |> Enum.uniq()
        |> Enum.sort_by(& &1.name)
    }

    Map.put(project, :problem, problem(project))
  end

  defp paths(nil), do: []
  defp paths(text), do: String.split(text, ",", trim: true)

  defp problem(%{dir: dir, files: files} = project) do
    paths = files ++ project.env_files

    if dir == nil or files == [] or Enum.any?([dir | paths], &(Path.type(&1) != :absolute)) or
         Enum.any?(files, &(Path.extname(&1) not in [".yml", ".yaml", ".json"])),
       do: "Docker doesn't know which files it was started with",
       else: Enum.find_value(paths, &unreadable/1)
  end

  defp unreadable(path) do
    case read(path) do
      {:ok, _text} -> nil
      {:error, message} -> message
    end
  end

  defp read(path) do
    with {:ok, local} <- Machine.local(path),
         {:ok, text} <- File.read(local),
         true <- String.valid?(text) do
      {:ok, text}
    else
      :error -> {:error, "Homeyard has no access to #{path}. Its container needs it as a volume"}
      false -> {:error, "#{path} isn't text"}
      {:error, :enoent} -> {:error, "#{path} isn't there anymore"}
      {:error, reason} -> {:error, "Homeyard can't read #{path}: #{:file.format_error(reason)}"}
    end
  end

  @doc """
  Starts managing a project. This doesn't change anything about it.
  """
  @spec adopt(String.t()) :: {:ok, App.id()} | {:error, String.t()}
  def adopt(name) do
    with {:ok, containers} <- Containers.fetch_containers(),
         %{problem: nil} = project <- Enum.find(list_projects(containers), &(&1.name == name)) do
      id = "compose-" <> String.replace(name, "_", "-")
      dir = Apps.app_dir(id)

      if File.exists?(dir) do
        {:error, "There is already an app named #{id}"}
      else
        File.mkdir_p!(dir)

        App.write_manifest!(
          %App{
            id: id,
            name: title(name),
            version: "-",
            tagline: "Runs from #{project.dir}",
            port: nil,
            source: :adopted,
            adopted: %{
              "project" => name,
              "dir" => project.dir,
              "files" => project.files,
              "env_files" => project.env_files
            }
          },
          dir
        )

        Apps.broadcast(:catalog_changed)
        {:ok, id}
      end
    else
      nil -> {:error, "#{name} isn't running anymore"}
      %{problem: problem} -> {:error, problem}
      {:error, reason} -> {:error, Client.error_message(reason)}
    end
  end

  defp title(name),
    do: name |> String.split(["-", "_"], trim: true) |> Enum.map_join(" ", &String.capitalize/1)

  @doc """
  Stops managing a project, which keeps running as it is.
  """
  @spec release(App.id()) :: :ok | {:error, String.t()}
  def release(id) do
    cond do
      is_map_key(Apps.list_operations(), id) ->
        {:error, "Wait until Homeyard is done with it"}

      find(id) ->
        # Only has files of Homeyard
        File.rm_rf!(Apps.app_dir(id))
        Apps.broadcast(:catalog_changed)
        :ok

      true ->
        :ok
    end
  end

  defp find(id), do: Enum.find(Apps.list_adopted(), &(&1.id == id))

  @doc """
  The Compose files of an app, and its `.env` file, as they are now.
  """
  @spec read_files(App.t()) :: {:ok, [file()]} | {:error, String.t()}
  def read_files(app) do
    Enum.reduce_while(editable(app), {:ok, []}, fn path, {:ok, files} ->
      case read(path) do
        {:ok, text} -> {:cont, {:ok, files ++ [%{path: path, text: text}]}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  defp editable(%{adopted: adopted}) do
    env = Path.join(adopted["dir"], ".env")

    env_files =
      case adopted["env_files"] do
        [] -> if(match?({:ok, _text}, read(env)), do: [env], else: [])
        files -> files
      end

    Enum.uniq(adopted["files"] ++ env_files)
  end

  @doc """
  The services that Compose would recreate, as the files aren't what they were
  started with.
  """
  @spec list_changed(App.t()) :: {:ok, [String.t()]} | {:error, String.t()}
  def list_changed(app) do
    with {:ok, command} <- command(app),
         {:ok, output} <- output(app, command, ["config", "--hash", "*"]),
         {:ok, containers} <- Project.containers(app.adopted["project"]) do
      hashes =
        for line <- String.split(output, "\n"),
            [service, hash] <- [String.split(line)],
            into: %{},
            do: {service, hash}

      {:ok,
       for container <- containers,
           service = Project.label(container, "service"),
           hash = hashes[service],
           hash != Project.label(container, "config-hash"),
           uniq: true do
         service
       end}
    end
  end

  @doc """
  Downloads the newest images and restarts what changed, in the background.

  The files are replaced by those in `files`, and `previous` is what they were
  when the user started to change them. Everything goes back when it doesn't start.
  """
  @spec change(App.id(), [file()], [file()]) :: :ok | {:error, String.t()}
  def change(id, files \\ [], previous \\ []) do
    with %App{} = app <- find(id) || {:error, "Homeyard doesn't manage this app anymore"},
         {:ok, current} <- read_files(app),
         {:ok, files} <- validate(files, previous, current) do
      progress = %{action: :edit, step: :downloading, percent: 0}

      case Operation.start(id, progress, &run_change(app, files, progress, &1)) do
        :ok -> :ok
        {:error, :busy} -> {:error, "Something is already being done with this app"}
      end
    end
  end

  # Keeps only those that are changed
  defp validate(files, previous, current) do
    text = fn files, path -> Enum.find_value(files, &(&1.path == path && &1.text)) end

    Enum.reduce_while(files, {:ok, []}, fn file, {:ok, changed} ->
      now = text.(current, file.path)
      new = now && same_line_ends(file.text, now)

      cond do
        now == nil ->
          {:halt, {:error, "#{file.path} isn't a file of this app"}}

        new == now ->
          {:cont, {:ok, changed}}

        now != text.(previous, file.path) ->
          {:halt,
           {:error, "#{file.path} was changed by something else. Open this page again to see it"}}

        true ->
          {:cont, {:ok, changed ++ [%{path: file.path, text: new, previous: now}]}}
      end
    end)
  end

  # Browsers can change these
  defp same_line_ends(text, original) do
    text = String.replace(text, "\r\n", "\n")
    if original =~ "\r\n", do: String.replace(text, "\n", "\r\n"), else: text
  end

  defp run_change(app, files, progress, report) do
    project = app.adopted["project"]
    images = Project.images(project)
    start? = not Project.stopped?(project)
    undo = %{files: Enum.map(files, &%{path: &1.path, text: &1.previous}), start: start?}

    with {:ok, before} <- Project.containers(project),
         {:ok, command} <- command(app),
         {:ok, old_services} <- services(app, command) do
      App.write_private!(undo_path(app.id), Jason.encode!(undo))

      result =
        try do
          with {:check, :ok} <- {:check, write(files)},
               {:check, {:ok, command}} <- {:check, command(app)},
               {:check, {:ok, new_services}} <- {:check, services(app, command)},
               {:check, :ok} <-
                 {:check, pull(app, command, &report.(%{progress | percent: &1}))},
               report.(%{progress | step: :restarting, percent: nil}),
               :ok <- up(command, start?),
               :ok <- delete_services(project, old_services -- new_services),
               do: if(start?, do: check_started(app, command), else: :ok)
        rescue
          error ->
            Logger.error(Exception.format(:error, error, __STACKTRACE__))
            {:error, Exception.message(error)}
        end

      result =
        case result do
          :ok ->
            :ok

          # Nothing was restarted yet
          {:check, {:error, message}} ->
            Project.restore_images(images)

            case write(undo.files) do
              :ok ->
                {:error, message}

              {:error, other} ->
                {:error, "#{message}\n\nThe files couldn't be put back: #{other}"}
            end

          {:error, message} ->
            Project.restore_images(images)

            # Others can be left from the new version
            added = fn ->
              with {:ok, now} <- Project.containers(project) do
                service = &Project.label(&1, "service")
                delete_services(project, Enum.map(now, service) -- Enum.map(before, service))
              end
            end

            with :ok <- go_back(app, undo.files, start?), :ok <- added.() do
              {:error, "#{message}\n\nHomeyard went back to how the app was before"}
            else
              {:error, other} -> {:error, "#{message}\n\nGoing back also failed: #{other}"}
            end
        end

      File.rm(undo_path(app.id))
      result
    end
  end

  defp go_back(app, files, start?) do
    with :ok <- write(files),
         {:ok, command} <- command(app),
         do: up(command, start?)
  end

  @doc """
  Goes back to the files from before a change, when Homeyard was stopped during it.
  """
  @spec resume_interrupted() :: :ok
  def resume_interrupted do
    for app <- Apps.list_adopted(),
        {:ok, text} <- [File.read(undo_path(app.id))],
        {:ok, %{"files" => files, "start" => start?}} <- [Jason.decode(text)] do
      Logger.warning("Homeyard was stopped while it changed #{app.id}")
      files = for file <- files, do: %{path: file["path"], text: file["text"]}

      Operation.start(app.id, %{action: :edit, step: :restarting, percent: nil}, fn _report ->
        with :ok <- go_back(app, files, start?), do: File.rm(undo_path(app.id))
      end)
    end

    :ok
  end

  defp undo_path(id), do: Path.join(Apps.app_dir(id), @undo)

  # Keeps the owner and permissions, and follows links
  defp write(files) do
    Enum.reduce_while(files, :ok, fn %{path: path, text: text}, :ok ->
      {:ok, local} = Machine.local(path)

      case File.write(local, text) do
        :ok ->
          {:cont, :ok}

        {:error, reason} ->
          {:halt, {:error, "Can't write #{path}: #{:file.format_error(reason)}"}}
      end
    end)
  end

  defp services(app, command) do
    with {:ok, output} <- output(app, command, ["--profile", "*", "config", "--services"]),
         do: {:ok, String.split(output)}
  end

  # An image that is built from a folder isn't on the internet
  defp pull(_app, command, report),
    do: Compose.pull(command, %{}, ["pull", "--ignore-buildable"], report)

  # Containers of services that aren't in the files are left alone, as they can be
  # of a profile that was used to start them
  defp up(command, start?),
    do: Compose.exec(command, %{}, ["up", if(start?, do: "--detach", else: "--no-start")])

  defp delete_services(_project, []), do: :ok

  defp delete_services(project, services) do
    with {:ok, containers} <- Project.containers(project) do
      containers
      |> Enum.filter(&(Project.label(&1, "service") in services))
      |> Enum.reduce_while(:ok, fn container, :ok ->
        case Client.delete_container(container.id) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end
  end

  defp check_started(app, command) do
    Project.check_started(app.adopted["project"], &Compose.last_logs(command, %{}, &1))
  end

  defp output(app, command, args),
    do: Compose.output(command, %{}, args, Path.join(Apps.app_dir(app.id), ".errors"))

  # Where to run Compose, and with which files
  defp command(%{adopted: adopted} = app) do
    dir = adopted["dir"]

    with {:ok, local} <- local(dir),
         {:ok, files} <- locals(adopted["files"]),
         {:ok, env_files} <- locals(adopted["env_files"]) do
      command = %{
        cd: local,
        options:
          ["--project-name", adopted["project"], "--project-directory", local] ++
            Enum.flat_map(env_files, &["--env-file", &1]) ++ Enum.flat_map(files, &["--file", &1])
      }

      if local == dir, do: {:ok, command}, else: render(app, command, dir, local)
    end
  end

  defp locals(paths) do
    Enum.reduce_while(paths, {:ok, []}, fn path, {:ok, locals} ->
      case local(path) do
        {:ok, local} -> {:cont, {:ok, locals ++ [local]}}
        error -> {:halt, error}
      end
    end)
  end

  defp local(path) do
    with :error <- Machine.local(path),
         do: {:error, "Homeyard has no access to #{path}. Its container needs it as a volume"}
  end

  defp render(app, command, dir, local) do
    with {:ok, json} <- output(app, command, ["config", "--format", "json"]),
         {:ok, config} <- Jason.decode(json),
         {:ok, config} <- convert(config, roots(dir, local)) do
      path = Path.join(Apps.app_dir(app.id), "rendered.json")
      App.write_private!(path, Jason.encode!(config))

      {:ok,
       %{
         cd: Path.dirname(path),
         options: [
           "--project-name",
           app.adopted["project"],
           "--project-directory",
           dir,
           "--file",
           path
         ]
       }}
    else
      {:error, %Jason.DecodeError{}} -> {:error, "Compose gave an unexpected answer"}
      {:error, message} -> {:error, message}
    end
  end

  @doc """
  The two places that a path differs in: `/srv/app` that is seen at
  `/host/srv/app` has `/` at `/host`.
  """
  @spec roots(Path.t(), Path.t()) :: {real :: Path.t(), local :: Path.t()}
  def roots(real, local), do: roots_of(split(real), split(local))

  defp split(path), do: path |> Path.split() |> Enum.reverse()

  defp roots_of([part | real], [part | local]) when part != "/", do: roots_of(real, local)

  defp roots_of(real, local),
    do: {real |> Enum.reverse() |> Path.join(), local |> Enum.reverse() |> Path.join()}

  # Those written as a whole path are of the machine already
  defp convert(config, roots) do
    home = System.user_home()

    sources =
      for {_name, service} <- config["services"] || %{},
          %{"type" => "bind", "source" => source} <- List.wrap(service["volumes"]),
          do: source

    if home && Enum.any?(sources, &(Machine.relative(&1, home) != nil)) do
      {:error, "Write the whole path instead of ~ in the Compose file"}
    else
      services =
        Map.new(config["services"] || %{}, fn {name, service} ->
          volumes =
            Enum.map(List.wrap(service["volumes"]), fn
              %{"type" => "bind", "source" => source} = bind ->
                %{bind | "source" => to_real(source, roots)}

              volume ->
                volume
            end)

          {name, if(volumes == [], do: service, else: %{service | "volumes" => volumes})}
        end)

      config = Map.put(config, "services", services)

      {:ok,
       for key <- ["secrets", "configs"], is_map(config[key]), reduce: config do
         config ->
           update_in(config[key], fn items ->
             Map.new(items, fn
               {name, %{"file" => file} = item} ->
                 {name, %{item | "file" => to_real(file, roots)}}

               item ->
                 item
             end)
           end)
       end}
    end
  end

  defp to_real(path, {real, local}) do
    case Machine.relative(path, local) do
      nil -> path
      parts -> Path.join([real | parts])
    end
  end
end
