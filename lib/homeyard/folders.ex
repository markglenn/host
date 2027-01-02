defmodule Homeyard.Folders do
  @moduledoc """
  The folders on this machine that can be given to an app.

  Only folders within the places that someone chose can be used. These are never the
  system, or the keys and settings in hidden folders. Symbolic links are followed
  first, so they can't lead out of these places.

  All paths are those of the machine, also when Homeyard runs in a container.
  """

  alias Homeyard.Machine
  alias Homeyard.Settings

  # An app that can change these can take over the machine, or break it.
  # Those in /private are what /etc, /tmp and /var link to on macOS.
  @system ~w(/bin /boot /dev /etc /lib /lib32 /lib64 /libx32 /proc /root /run /sbin /sys
             /tmp /usr /var /private/etc /private/tmp /private/var)

  @setting "folders"

  @max_links 40

  @type listing :: %{
          path: Path.t() | nil,
          parent: Path.t() | nil,
          usable: boolean(),
          folders: [%{name: String.t(), path: Path.t()}]
        }

  @doc """
  The places to pick folders in, as far as they exist.
  """
  @spec roots() :: [Path.t()]
  def roots do
    for root <- fixed_places() ++ added(),
        {:ok, real} <- [resolve(root)],
        dir?(real),
        uniq: true,
        do: real
  end

  @doc """
  The places to pick folders in: those from the configuration or the volumes of
  Homeyard's container, as far as they exist, and those that were added.
  """
  @spec places() :: [%{path: Path.t(), added: boolean(), found: boolean()}]
  def places do
    added = added()

    fixed =
      for path <- fixed_places(), path not in added, dir?(path), uniq: true do
        %{path: path, added: false, found: true}
      end

    fixed ++ for path <- added, do: %{path: path, added: true, found: dir?(path)}
  end

  @doc """
  Adds a place to pick folders in.
  """
  @spec add_place(String.t()) :: {:ok, Path.t()} | {:error, String.t()}
  def add_place(path) do
    path = String.trim(path)

    with {:ok, real} <- existing(path),
         :ok <- validate_place(real) do
      if real in roots(),
        do: {:error, "#{real} is already there"},
        else: with(:ok <- put_added(added() ++ [real]), do: {:ok, real})
    end
  end

  @doc """
  Removes a place that was added. Apps keep the folders that they have in it.
  """
  @spec remove_place(Path.t()) :: :ok
  def remove_place(path), do: put_added(List.delete(added(), path))

  @doc """
  Lists the folders in any folder of this machine, to choose a place from. Starts at
  the top for `nil`. Here, `usable` is whether the folder can be added as a place.
  """
  @spec browse(Path.t() | nil) :: {:ok, listing()} | {:error, String.t()}
  def browse(nil) do
    with :ok <- check_whole_machine(),
         {:ok, names} <- ls("/") do
      # Disks of a desktop are in a folder of the system
      paths = Enum.map(names, &("/" <> &1)) ++ ["/run/media"]

      {:ok, %{path: nil, parent: nil, usable: false, folders: browsable(paths)}}
    end
  end

  def browse(path) do
    with {:ok, real} <- existing(path),
         :ok <- validate_place(real),
         {:ok, names} <- ls(real) do
      parent = if real != "/run/media" and Path.dirname(real) != "/", do: Path.dirname(real)
      folders = names |> Enum.map(&Path.join(real, &1)) |> browsable()
      {:ok, %{path: real, parent: parent, usable: real not in roots(), folders: folders}}
    end
  end

  defp browsable(paths) do
    for path <- Enum.sort_by(paths, &String.downcase/1),
        {:ok, real} <- [resolve(path)],
        validate_place(real) == :ok and dir?(real),
        do: %{
          name: if(path == "/run/media", do: "run/media", else: Path.basename(path)),
          path: path
        }
  end

  defp check_whole_machine do
    if Machine.container?() do
      with {:ok, shared} <- Machine.shared() do
        if "/" in shared,
          do: :ok,
          else:
            {:error,
             "Homeyard only has some folders of this machine. Add others to its container's volumes"}
      end
    else
      :ok
    end
  end

  defp existing(path) do
    with true <- String.valid?(path) and not String.contains?(path, "\0"),
         {:ok, real} <- resolve(path),
         true <- dir?(real) do
      {:ok, real}
    else
      {:error, :einval} ->
        {:error, "Give the whole path, such as /volume1"}

      {:error, :eacces} ->
        {:error, "The user that runs Homeyard has no access to #{path}"}

      _ ->
        if Machine.container?(),
          do: {:error, "Homeyard can't find #{path}. Its container needs it as a volume"},
          else: {:error, "There is no folder #{path}"}
    end
  end

  defp validate_place(real) do
    cond do
      system?(real) ->
        {:error, "Apps can't use the folders of the system"}

      real |> Path.split() |> Enum.any?(&String.starts_with?(&1, ".")) ->
        {:error, "Apps can't use hidden folders"}

      in_data_dir?(real) ->
        {:error, "Homeyard keeps the passwords of apps there"}

      true ->
        :ok
    end
  end

  @doc """
  Whether a path is part of the system, without following links.
  """
  @spec system?(Path.t()) :: boolean()
  def system?(path) do
    path == "/" or
      (Enum.any?(@system, &inside?(path, &1)) and not inside?(path, "/run/media"))
  end

  @doc """
  Whether a folder has nothing of the system, of Homeyard, or hidden.
  """
  @spec safe?(Path.t()) :: boolean()
  def safe?(path) do
    real =
      case resolve(path) do
        {:ok, real} -> real
        {:error, _reason} -> path
      end

    validate_place(real) == :ok and not has_data_dir?(real)
  end

  defp inside?(path, parent), do: Machine.relative(path, parent) != nil

  defp added do
    case Settings.get(@setting) do
      nil -> []
      json -> Jason.decode!(json)
    end
  end

  defp put_added(paths), do: Settings.put(@setting, Jason.encode!(paths))

  # None, unless the one who installed Homeyard chose them
  defp fixed_places, do: configured() || shared()

  defp configured, do: Application.get_env(:homeyard, __MODULE__, [])[:roots]

  # Folders that were given to the container of Homeyard one by one, instead of with
  # everything else on the machine
  defp shared do
    with true <- Machine.container?(),
         {:ok, shared} <- Machine.shared(),
         false <- "/" in shared do
      Enum.reject(shared, &has_data_dir?/1)
    else
      _ -> []
    end
  end

  defp usable?(real, roots),
    do: (real not in roots or whole?(real)) and not home?(real) and not has_data_dir?(real)

  # Someone chose these, so an app can have all of it. But not a home folder, which
  # has keys and settings in hidden folders.
  defp whole?(root), do: root in added() or (configured() == nil and root in shared())

  defp home?(path) do
    path in ["/home", "/Users", System.user_home()] or Path.dirname(path) in ["/home", "/Users"]
  end

  @doc """
  Lists the folders in a folder, or the places to start from for `nil`. There are
  none until someone adds them.
  """
  @spec list(Path.t() | nil) :: {:ok, listing()} | {:error, String.t()}
  def list(nil) do
    folders = for root <- roots(), do: %{name: root, path: root}

    with :ok <- check_access(folders),
         do: {:ok, %{path: nil, parent: nil, usable: false, folders: folders}}
  end

  def list(path) do
    roots = roots()

    with {:ok, real} <- find(path, roots),
         {:ok, names} <- ls(real) do
      folders =
        for name <- Enum.sort_by(names, &String.downcase/1),
            path = Path.join(real, name),
            match?({:ok, _}, find(path, roots)),
            do: %{name: name, path: path}

      root? = real in roots
      parent = if root?, do: nil, else: Path.dirname(real)
      {:ok, %{path: real, parent: parent, usable: usable?(real, roots), folders: folders}}
    end
  end

  defp check_access([]) do
    if Machine.container?() do
      with {:ok, shared} <- Machine.shared() do
        if "/" in shared,
          do: :ok,
          else:
            {:error,
             "Homeyard has no folders of this machine. Add them to its container's volumes"}
      end
    else
      :ok
    end
  end

  defp check_access(_folders), do: :ok

  @doc """
  Checks that a folder may be given to an app, and returns its real path.
  """
  @spec validate(Path.t()) :: {:ok, Path.t()} | {:error, String.t()}
  def validate(path) do
    roots = roots()

    with {:ok, real} <- find(path, roots) do
      if usable?(real, roots),
        do: {:ok, real},
        else: {:error, "Pick a folder inside #{real}, not all of it"}
    end
  end

  @doc """
  Checks a folder that an app already had, and returns its real path. Its place may
  have been removed since.
  """
  @spec validate_kept(Path.t()) :: {:ok, Path.t()} | {:error, String.t()}
  def validate_kept(path) do
    with {:error, _message} = error <- validate(path) do
      with {:ok, real} <- existing(path),
           :ok <- validate_place(real),
           false <- home?(real) or has_data_dir?(real) do
        {:ok, real}
      else
        _ -> error
      end
    end
  end

  @doc """
  Whether a folder has nothing in it, also no hidden files.
  """
  @spec empty?(Path.t()) :: boolean()
  def empty?(path) do
    with {:ok, local} <- Machine.local(path),
         do: File.ls(local) == {:ok, []},
         else: (:error -> false)
  end

  @doc """
  Creates a folder.
  """
  @spec create(Path.t(), String.t()) :: {:ok, Path.t()} | {:error, String.t()}
  def create(parent, name) do
    name = String.trim(name)

    with {:ok, real} <- find(parent, roots()),
         :ok <- validate_name(name),
         path = Path.join(real, name),
         {:ok, local} <- Machine.local(path),
         :ok <- File.mkdir(local) do
      {:ok, path}
    else
      {:error, reason} when is_atom(reason) -> {:error, "#{name}: #{:file.format_error(reason)}"}
      {:error, message} -> {:error, message}
      :error -> {:error, "Homeyard has no access to #{parent}"}
    end
  end

  defp validate_name(name) do
    if name == "" or String.starts_with?(name, ".") or String.contains?(name, ["/", "\0"]),
      do: {:error, "A folder's name can't be empty, start with a dot or have a slash"},
      else: :ok
  end

  defp ls(path) do
    {:ok, local} = Machine.local(path)

    case File.ls(local) do
      # Other names can't be shown, or be written in a Compose file
      {:ok, names} -> {:ok, Enum.filter(names, &String.valid?/1)}
      {:error, reason} -> {:error, "Can't open #{path}: #{:file.format_error(reason)}"}
    end
  end

  # The real path of a folder in one of the roots
  defp find(path, roots) do
    with true <- is_binary(path) and String.valid?(path) and not String.contains?(path, "\0"),
         {:ok, real} <- resolve(path),
         true <- dir?(real) do
      if allowed?(real, roots), do: {:ok, real}, else: {:error, "Apps can't use #{path}"}
    else
      _ -> {:error, "There is no such folder"}
    end
  end

  defp allowed?(real, roots) do
    in_root? =
      Enum.any?(roots, fn root ->
        case Machine.relative(real, root) do
          nil -> false
          parts -> not Enum.any?(parts, &String.starts_with?(&1, "."))
        end
      end)

    in_root? and not in_data_dir?(real)
  end

  # Have the passwords of the installed apps
  defp in_data_dir?(real), do: Enum.any?(data_dirs(), &(Machine.relative(real, &1) != nil))

  defp has_data_dir?(path), do: Enum.any?(data_dirs(), &(Machine.relative(&1, path) != nil))

  defp data_dirs do
    config = Application.fetch_env!(:homeyard, Homeyard.Apps)

    for path <- [config[:data_dir], config[:backups_dir]],
        {:ok, path} <- [Machine.real(path)] do
      # They don't exist until the first app is installed or backed up
      case resolve(path) do
        {:ok, real} -> real
        {:error, _reason} -> path
      end
    end
  end

  defp dir?(path) do
    case Machine.local(path) do
      {:ok, local} -> File.dir?(local)
      :error -> false
    end
  end

  defp resolve(path) do
    case Path.type(path) do
      :absolute -> resolve(Path.split(path) |> tl(), "/", @max_links)
      _ -> {:error, :einval}
    end
  end

  defp resolve([], real, _links), do: {:ok, real}
  defp resolve(_parts, _real, 0), do: {:error, :eloop}
  defp resolve(["." | rest], real, links), do: resolve(rest, real, links)
  defp resolve([".." | rest], real, links), do: resolve(rest, Path.dirname(real), links)

  defp resolve([part | rest], real, links) do
    path = Path.join(real, part)

    case read_link(path) do
      {:ok, "/" <> _ = target} -> resolve(tl(Path.split(target)) ++ rest, "/", links - 1)
      {:ok, target} -> resolve(Path.split(target) ++ rest, real, links - 1)
      {:error, :einval} -> resolve(rest, path, links)
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_link(path) do
    with :error <- Machine.local(path) do
      # Homeyard can't see the folders above one that was shared, but they do exist
      with {:ok, shared} <- Machine.shared(),
           true <- Enum.any?(shared, &Machine.relative(&1, path)) do
        {:error, :einval}
      else
        _ -> {:error, :enoent}
      end
    else
      {:ok, local} -> File.read_link(local)
    end
  end
end
