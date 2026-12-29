defmodule Host.Apps.Backup do
  @moduledoc """
  A copy of an app's volumes, and of the folder it was installed in.

  Each is a folder, in the folder of its app:

      gitea/20261227T081500Z/
        backup.json                    what is in it
        gitea/                         the files the app was installed with
        volumes/host-gitea_data.tar.gz
        folder.tar.gz                  what the app keeps in its own folder, if it does

  Host may not have access to the files of an app, so Docker reads and writes
  them. It can only do so in a container. A helper is created for that from the
  app's own image, as that is always there. It is never started.

  While a backup is made its folder ends in `.partial`, so one that was
  interrupted can't be mistaken for a backup.
  """

  require Logger

  alias Host.Apps.App
  alias Host.Apps.Folder
  alias Host.Docker.Client
  alias Host.Machine
  alias Host.Metrics

  @enforce_keys [:id, :app_id, :version, :made_at, :kind, :volumes, :path]
  defstruct @enforce_keys ++ [:folder]

  @type id :: String.t()

  @typedoc "Made by the user, or before restoring, updating or editing"
  @type kind :: :manual | :restore | :update | :edit

  @type t :: %__MODULE__{
          id: id(),
          app_id: App.id(),
          version: String.t(),
          made_at: DateTime.t(),
          kind: kind(),
          volumes: [map()],
          folder: map() | nil,
          path: Path.t()
        }

  @manifest "backup.json"
  @files Folder.files()
  @restoring "restoring.json"

  # A volume or folder is mounted here in the helper
  @parent "/host-backup"
  @mount "/host-backup/data"

  # The number of backups from before an update or edit to keep for each app
  @keep_automatic 3

  @chunk 262_144
  @report_every 25_000_000

  # A full disk would also break the apps that use it
  @keep_free 1_000_000_000

  @doc """
  Lists the backups of an app, with the newest first.
  """
  @spec list(App.id()) :: [t()]
  def list(app_id) do
    for path <- Path.wildcard(Path.join([dir(), app_id, "*", @manifest])),
        path = Path.dirname(path),
        Path.extname(path) != ".partial",
        {:ok, backup} <- [read(app_id, path)] do
      backup
    end
    |> Enum.sort_by(& &1.id, :desc)
  end

  @doc """
  The apps that have a backup, as they were in the last one.
  """
  @spec list_apps() :: [App.t()]
  def list_apps do
    for path <- Path.wildcard(Path.join(dir(), "*")),
        [backup | _] <- [list(Path.basename(path))],
        {:ok, app} <- [App.read(files_path(backup))],
        do: app
  end

  @spec get(App.id(), id()) :: t() | nil
  def get(app_id, id), do: Enum.find(list(app_id), &(&1.id == id))

  @doc """
  The space that a backup takes up, in bytes.
  """
  @spec size(t()) :: non_neg_integer()
  def size(backup) do
    files = backup.volumes ++ List.wrap(backup.folder)
    files |> Enum.map(& &1["size"]) |> Enum.sum()
  end

  @doc """
  The folder with the files that the app was installed with.
  """
  @spec files_path(t()) :: Path.t()
  def files_path(backup), do: Path.join(backup.path, backup.app_id)

  @spec delete(t()) :: :ok
  def delete(backup) do
    File.rm_rf!(backup.path)
    :ok
  end

  @doc """
  Deletes the older backups that were made before an update or edit.
  """
  @spec prune_automatic(App.id()) :: :ok
  def prune_automatic(app_id) do
    app_id
    |> list()
    |> Enum.filter(&(&1.kind in [:update, :edit]))
    |> Enum.drop(@keep_automatic)
    |> Enum.each(&delete/1)
  end

  @doc """
  Starts a backup, which only counts after `finish/1`.

  `running?` is whether the app has to be started again afterwards, for when Host
  is stopped before that.
  """
  @spec start(App.t(), kind(), boolean()) :: t()
  def start(app, kind, running?) do
    discard(app.id)
    made_at = unused_time(app.id, DateTime.truncate(DateTime.utc_now(), :second))
    id = Calendar.strftime(made_at, "%Y%m%dT%H%M%SZ")

    backup = %__MODULE__{
      id: id,
      app_id: app.id,
      version: app.version,
      made_at: made_at,
      kind: kind,
      volumes: [],
      path: Path.join([dir(), app.id, id <> ".partial"])
    }

    # The passwords of the app are in there
    make_private_dir!(dir())
    make_private_dir!(Path.join(dir(), app.id))
    make_private_dir!(backup.path)
    if running?, do: File.touch!(Path.join(backup.path, "running"))
    backup
  end

  defp unused_time(app_id, time) do
    if get(app_id, Calendar.strftime(time, "%Y%m%dT%H%M%SZ")),
      do: unused_time(app_id, DateTime.add(time, 1)),
      else: time
  end

  @doc """
  Copies the files in the app's folder and the volumes of its Compose project.

  Calls `report` with the number of bytes that were read.
  """
  @spec save(t(), Path.t(), String.t(), (non_neg_integer() -> any())) ::
          {:ok, t()} | {:error, String.t()}
  def save(backup, app_dir, project, report) do
    make_private_dir!(files_path(backup))
    make_private_dir!(Path.join(backup.path, "volumes"))

    for file <- @files,
        do: File.cp!(Path.join(app_dir, file), Path.join(files_path(backup), file))

    # Only some apps have it
    File.cp(
      Path.join(app_dir, Folder.original()),
      Path.join(files_path(backup), Folder.original())
    )

    with {:ok, image} <- image(backup),
         {:ok, volumes} <- Client.list_volumes(project) do
      volumes
      |> Enum.sort_by(& &1["Name"])
      |> Enum.reduce_while({:ok, [], 0}, fn volume, {:ok, saved, read} ->
        case save_volume(backup, image, volume, &report.(read + &1)) do
          {:ok, volume, size} -> {:cont, {:ok, [volume | saved], read + size}}
          {:error, message} -> {:halt, {:error, message}}
        end
      end)
      |> case do
        {:ok, saved, read} ->
          with {:ok, folder} <- save_folder(backup, image, app_dir, &report.(read + &1)),
               do: {:ok, %{backup | volumes: Enum.reverse(saved), folder: folder}}

        {:error, message} ->
          {:error, message}
      end
    end
  end

  @doc """
  Completes a backup that was saved.
  """
  @spec finish(t()) :: t()
  def finish(backup) do
    manifest = %{
      version: backup.version,
      made_at: backup.made_at,
      kind: backup.kind,
      volumes: backup.volumes,
      folder: backup.folder
    }

    File.write!(Path.join(backup.path, @manifest), Jason.encode!(manifest, pretty: true))
    File.rm(Path.join(backup.path, "running"))

    path = String.replace_suffix(backup.path, ".partial", "")
    File.rename!(backup.path, path)
    %{backup | path: path}
  end

  @doc """
  Removes what is left of a backup that wasn't finished.
  """
  @spec discard(App.id()) :: :ok
  def discard(app_id),
    do:
      [dir(), app_id, "*.partial"] |> Path.join() |> Path.wildcard() |> Enum.each(&File.rm_rf!/1)

  @doc """
  Checks that a backup is still the same as when it was made.
  """
  @spec verify(t()) :: :ok | {:error, String.t()}
  def verify(backup) do
    files? = Enum.all?(@files, &File.regular?(Path.join(files_path(backup), &1)))

    volumes? =
      Enum.all?(backup.volumes, &(checksum(volume_path(backup, &1)) == &1["sha256"]))

    folder? = backup.folder == nil or checksum(folder_path(backup)) == backup.folder["sha256"]

    if files? and volumes? and folder?,
      do: :ok,
      else: {:error, "This backup is damaged, so it can't be restored"}
  end

  @doc """
  Replaces the volumes of a Compose project by those of a backup, and puts the
  app's data in its folder. The files of Host aren't restored.

  Nothing may use the volumes, and the folder must be new. Calls `report` with the percentage that is done.
  """
  @spec load(t(), Path.t(), String.t(), (0..100 -> any())) :: :ok | {:error, String.t()}
  def load(backup, app_dir, project, report) do
    total = max(size(backup), 1)

    with {:ok, image} <- image(backup),
         {:ok, current} <- Client.list_volumes(project),
         :ok <- each(current, &Client.delete_volume(&1["Name"])) do
      backup.volumes
      |> Enum.reduce_while({:ok, 0}, fn volume, {:ok, done} ->
        case load_volume(backup, image, volume, &report.(div(100 * (done + &1), total))) do
          :ok -> {:cont, {:ok, done + volume["size"]}}
          {:error, message} -> {:halt, {:error, message}}
        end
      end)
      |> case do
        {:ok, done} ->
          load_folder(backup, image, app_dir, &report.(div(100 * (done + &1), total)))

        {:error, message} ->
          {:error, message}
      end
    end
  end

  @doc """
  Remembers that a backup is being restored, to continue if Host is stopped.
  """
  @spec put_restoring(App.id(), map()) :: :ok
  def put_restoring(app_id, restoring),
    do: File.write!(Path.join([dir(), app_id, @restoring]), Jason.encode!(restoring))

  @spec delete_restoring(App.id()) :: :ok
  def delete_restoring(app_id) do
    File.rm(Path.join([dir(), app_id, @restoring]))
    :ok
  end

  @doc """
  The apps for which making or restoring a backup was interrupted.
  """
  @spec list_interrupted() :: [{App.id(), {:backup, running? :: boolean()} | {:restore, map()}}]
  def list_interrupted do
    restores =
      for path <- Path.wildcard(Path.join([dir(), "*", @restoring])),
          {:ok, text} <- [File.read(path)],
          {:ok, restoring} <- [Jason.decode(text)],
          do: {path |> Path.dirname() |> Path.basename(), {:restore, restoring}}

    backups =
      for path <- Path.wildcard(Path.join([dir(), "*", "*.partial"])) do
        running? = File.exists?(Path.join(path, "running"))
        {path |> Path.dirname() |> Path.basename(), {:backup, running?}}
      end

    Enum.uniq_by(restores ++ backups, &elem(&1, 0))
  end

  defp read(app_id, path) do
    with {:ok, text} <- File.read(Path.join(path, @manifest)),
         {:ok, %{"version" => version, "made_at" => made_at, "volumes" => volumes} = manifest}
         when is_list(volumes) <- Jason.decode(text),
         {:ok, made_at, _offset} <- DateTime.from_iso8601(made_at) do
      {:ok,
       %__MODULE__{
         id: Path.basename(path),
         app_id: app_id,
         version: version,
         made_at: made_at,
         kind: kind(manifest["kind"]),
         volumes: volumes,
         folder: manifest["folder"],
         path: path
       }}
    else
      _ ->
        Logger.warning("Ignored the backup in #{path}, as its #{@manifest} can't be read")
        :error
    end
  end

  defp kind("restore"), do: :restore
  defp kind("update"), do: :update
  defp kind("edit"), do: :edit
  defp kind(_kind), do: :manual

  # Any image will do, but this one is there already or needed anyway
  defp image(backup) do
    path = Path.join(files_path(backup), "docker-compose.yml")

    with {:ok, %{"services" => services}} when is_map(services) <- YamlElixir.read_from_file(path),
         image when is_binary(image) <- Enum.find_value(services, fn {_, s} -> s["image"] end) do
      {:ok, image}
    else
      _ -> {:error, "The app has no image"}
    end
  end

  defp save_volume(backup, image, volume, report) do
    saved = %{
      "name" => volume["Name"],
      "driver" => volume["Driver"],
      "options" => volume["Options"],
      "labels" => volume["Labels"]
    }

    mount = volume_mount(volume["Name"])

    with {:ok, file, read} <-
           save_archive(backup, image, mount, volume_path(backup, saved), report),
         do: {:ok, Map.merge(saved, file), read}
  end

  # An app only has data there when its Compose file says so
  defp save_folder(backup, image, app_dir, report) do
    if Folder.data?(app_dir) do
      with {:ok, mount} <- folder_mount(app_dir),
           {:ok, file, _read} <- save_archive(backup, image, mount, folder_path(backup), report),
           do: {:ok, file}
    else
      {:ok, nil}
    end
  end

  defp save_archive(backup, image, mount, path, report) do
    File.touch!(path)
    File.chmod!(path, 0o600)

    with_helper(backup.app_id, image, Map.put(mount, :ReadOnly, true), fn helper ->
      file = File.open!(path, [:write, :raw, :binary])
      zlib = :zlib.open()

      try do
        # The app is down in the meantime, so being fast matters more than size
        :ok = :zlib.deflateInit(zlib, :best_speed, :deflated, 31, 8, :default)

        state = %{
          file: file,
          zlib: zlib,
          hash: :crypto.hash_init(:sha256),
          read: 0,
          size: 0,
          reported: nil,
          tail: "",
          error: nil
        }

        with {:ok, %{error: nil} = state} <-
               Client.read_archive(helper, @mount, state, &save_chunk(&1, &2, path, report)),
             :ok <- validate_end(state),
             %{error: nil} = state <- write(state, :zlib.deflate(zlib, "", :finish)),
             :ok <- :file.sync(file) do
          hash = state.hash |> :crypto.hash_final() |> Base.encode16(case: :lower)
          {:ok, %{"size" => state.size, "sha256" => hash}, state.read}
        else
          {:ok, %{error: message}} -> {:error, message}
          %{error: message} -> {:error, message}
          {:error, reason} when is_atom(reason) -> {:error, file_error(reason)}
          {:error, message} -> {:error, message}
        end
      after
        :zlib.close(zlib)
        File.close(file)
      end
    end)
  end

  defp save_chunk(data, state, path, report) do
    with %{error: nil} = state <- check_space(state, path, report),
         %{error: nil} = state <- write(state, :zlib.deflate(state.zlib, data)) do
      {:cont, %{state | read: state.read + byte_size(data), tail: tail(state.tail, data)}}
    else
      state -> {:halt, state}
    end
  end

  defp check_space(state, path, report) do
    step = div(state.read, @report_every)

    if step == state.reported do
      state
    else
      report.(state.read)

      case Metrics.disk(Path.dirname(path)) do
        %{free: free} when free < @keep_free ->
          %{state | error: "There isn't enough space on the disk for a backup"}

        _ ->
          %{state | reported: step}
      end
    end
  end

  defp write(state, data) do
    case :file.write(state.file, data) do
      :ok ->
        size = state.size + IO.iodata_length(data)
        %{state | size: size, hash: :crypto.hash_update(state.hash, data)}

      {:error, reason} ->
        %{state | error: file_error(reason)}
    end
  end

  defp file_error(reason), do: "Can't write the backup: #{:file.format_error(reason)}"

  defp tail(_tail, data) when byte_size(data) >= 1024,
    do: :binary.copy(binary_part(data, byte_size(data), -1024))

  defp tail(tail, data) do
    all = tail <> data
    binary_part(all, byte_size(all), -min(byte_size(all), 1024))
  end

  # When Docker can't read something halfway, its response just ends. A complete
  # archive always ends with two empty blocks.
  defp validate_end(%{read: read, tail: tail}) do
    if rem(read, 512) == 0 and tail == <<0::size(1024)-unit(8)>>,
      do: :ok,
      else: {:error, "Docker couldn't read all data of the app"}
  end

  defp load_volume(backup, image, volume, report) do
    params = %{
      Name: volume["name"],
      Driver: volume["driver"],
      DriverOpts: volume["options"] || %{},
      # Compose recognizes its volumes by these
      Labels: volume["labels"] || %{}
    }

    with :ok <- Client.create_volume(params) do
      load_archive(
        backup,
        image,
        volume_mount(volume["name"]),
        volume_path(backup, volume),
        report
      )
    end
  end

  defp load_folder(%{folder: nil}, _image, _app_dir, _report), do: :ok

  defp load_folder(backup, image, app_dir, report) do
    File.mkdir_p!(app_dir)

    with {:ok, mount} <- folder_mount(app_dir),
         do: load_archive(backup, image, mount, folder_path(backup), report)
  end

  defp load_archive(backup, image, mount, path, report) do
    with_helper(backup.app_id, image, mount, fn helper ->
      body =
        path
        |> File.stream!(@chunk)
        |> Stream.transform(0, fn data, done ->
          report.(done)
          {[data], done + byte_size(data)}
        end)

      Client.write_archive(helper, @parent, body)
    end)
  end

  # Docker would add the files that the image has there without the option
  defp volume_mount(name),
    do: %{Type: "volume", Source: name, Target: @mount, VolumeOptions: %{NoCopy: true}}

  defp folder_mount(app_dir) do
    case Machine.real(app_dir) do
      {:ok, path} -> {:ok, %{Type: "bind", Source: path, Target: @mount}}
      :error -> {:error, "Host doesn't know where #{app_dir} is on this machine"}
    end
  end

  defp with_helper(app_id, image, mount, fun) do
    name = "host-backup-#{app_id}"

    params = %{
      Image: image,
      # Never runs, but Docker wants one for images that have none
      Cmd: ["true"],
      Labels: %{"host.helper" => "true", "host.name" => "Backup of #{app_id}"},
      HostConfig: %{NetworkMode: "none", Mounts: [mount]}
    }

    # One can be left from when Host was stopped
    with :ok <- Client.delete_container(name),
         {:ok, helper} <- Client.create_container(name, params) do
      try do
        fun.(helper)
      after
        Client.delete_container(name)
      end
    end
  end

  defp each(items, fun) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case fun.(item) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp checksum(path) do
    if File.regular?(path) do
      path
      |> File.stream!(@chunk)
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)
    end
  end

  # Docker only allows names without slashes, but this file could be changed
  defp volume_path(backup, %{"name" => name}),
    do: Path.join([backup.path, "volumes", Path.basename(name) <> ".tar.gz"])

  defp folder_path(backup), do: Path.join(backup.path, "folder.tar.gz")

  defp make_private_dir!(path) do
    File.mkdir_p!(path)
    File.chmod!(path, 0o700)
  end

  @doc """
  The folder with the backups of all apps.
  """
  @spec dir() :: Path.t()
  def dir, do: Application.fetch_env!(:host, Host.Apps)[:backups_dir]
end
