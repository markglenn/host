defmodule Homeyard.Folders do
  @moduledoc """
  The folders on this machine that can be given to an app.

  Only folders within certain places can be used. An app could otherwise get
  hold of the system, or of the keys and settings in hidden folders. Symbolic
  links are followed first, so they can't lead out of these places.

  All paths are those of the machine, also when Homeyard runs in a container.
  """

  alias Homeyard.Machine
  alias Homeyard.Settings

  @places ["/mnt", "/media", "/run/media", "/srv"]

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
  The places to pick folders in: those that are always there, as far as they
  exist, and those that were added.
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
  @spec add_place(String.t()) :: :ok | {:error, String.t()}
  def add_place(path) do
    path = String.trim(path)

    with {:ok, real} <- existing(path),
         :ok <- validate_place(real) do
      if real in roots(),
        do: {:error, "#{real} is already there"},
        else: put_added(added() ++ [real])
    end
  end

  @doc """
  Removes a place that was added. Apps keep the folders that they have in it.
  """
  @spec remove_place(Path.t()) :: :ok
  def remove_place(path), do: put_added(List.delete(added(), path))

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

  defp fixed_places, do: Application.get_env(:homeyard, __MODULE__, [])[:roots] || default_roots()

  defp default_roots, do: homes() ++ @places ++ shared()

  # The container of Homeyard has no home folder, so those of all users can be used.
  # That of the user that the installer makes is /var/lib/homeyard, with the data of
  # Homeyard, so apps can't use it.
  defp homes do
    with true <- Machine.container?(),
         {:ok, local} <- Machine.local("/home"),
         {:ok, names} <- File.ls(local) do
      for name <- Enum.sort(names),
          String.valid?(name) and not String.starts_with?(name, "."),
          do: "/home/#{name}"
    else
      false -> for home <- List.wrap(home()), not system?(home), do: home
      _ -> []
    end
  end

  defp home,
    do: Application.get_env(:homeyard, __MODULE__, [])[:home] || System.user_home()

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
    do: (real not in roots or whole?(real)) and not has_data_dir?(real)

  # Someone chose these, so an app can have all of it
  defp whole?(root),
    do: root in added() or (root in shared() and root not in (@places ++ homes()))

  @doc """
  Lists the folders in a folder, or the places to start from for `nil`.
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
      with {:ok, _shared} <- Machine.shared(),
           do:
             {:error,
              "Homeyard has no folders of this machine. Add them to its container's volumes"}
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
