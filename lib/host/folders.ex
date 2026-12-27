defmodule Host.Folders do
  @moduledoc """
  The folders on this machine that can be given to an app.

  Only folders within certain places can be used. An app could otherwise get
  hold of the system, or of the keys and settings in hidden folders. Symbolic
  links are followed first, so they can't lead out of these places.
  """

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
    roots =
      Application.get_env(:host, __MODULE__, [])[:roots] ||
        Enum.reject([System.user_home(), "/mnt", "/media", "/run/media", "/srv"], &is_nil/1)

    for root <- roots, {:ok, real} <- [resolve(root)], File.dir?(real), uniq: true, do: real
  end

  @doc """
  Lists the folders in a folder, or the places to start from for `nil`.
  """
  @spec list(Path.t() | nil) :: {:ok, listing()} | {:error, String.t()}
  def list(nil) do
    folders = for root <- roots(), do: %{name: root, path: root}
    {:ok, %{path: nil, parent: nil, usable: false, folders: folders}}
  end

  def list(path) do
    with {:ok, real} <- find(path),
         {:ok, names} <- ls(real) do
      folders =
        for name <- Enum.sort_by(names, &String.downcase/1),
            path = Path.join(real, name),
            File.dir?(path) and match?({:ok, _}, find(path)),
            do: %{name: name, path: path}

      root? = real in roots()
      parent = if root?, do: nil, else: Path.dirname(real)
      {:ok, %{path: real, parent: parent, usable: not root?, folders: folders}}
    end
  end

  @doc """
  Checks that a folder may be given to an app, and returns its real path.
  """
  @spec validate(Path.t()) :: {:ok, Path.t()} | {:error, String.t()}
  def validate(path) do
    with {:ok, real} <- find(path) do
      if real in roots(),
        do: {:error, "Pick a folder inside #{real}, not all of it"},
        else: {:ok, real}
    end
  end

  @doc """
  Creates a folder.
  """
  @spec create(Path.t(), String.t()) :: {:ok, Path.t()} | {:error, String.t()}
  def create(parent, name) do
    name = String.trim(name)

    with {:ok, real} <- find(parent),
         :ok <- validate_name(name),
         path = Path.join(real, name),
         :ok <- File.mkdir(path) do
      {:ok, path}
    else
      {:error, reason} when is_atom(reason) -> {:error, "#{name}: #{:file.format_error(reason)}"}
      {:error, message} -> {:error, message}
    end
  end

  defp validate_name(name) do
    if name == "" or String.starts_with?(name, ".") or String.contains?(name, ["/", "\0"]),
      do: {:error, "A folder's name can't be empty, start with a dot or have a slash"},
      else: :ok
  end

  defp ls(path) do
    case File.ls(path) do
      # Other names can't be shown, or be written in a Compose file
      {:ok, names} -> {:ok, Enum.filter(names, &String.valid?/1)}
      {:error, reason} -> {:error, "Can't open #{path}: #{:file.format_error(reason)}"}
    end
  end

  # The real path of a folder in one of the roots
  defp find(path) do
    with true <- is_binary(path) and String.valid?(path) and not String.contains?(path, "\0"),
         {:ok, real} <- resolve(path),
         true <- File.dir?(real) do
      if allowed?(real), do: {:ok, real}, else: {:error, "Apps can't use #{path}"}
    else
      _ -> {:error, "There is no such folder"}
    end
  end

  defp allowed?(real) do
    in_root? =
      Enum.any?(roots(), fn root ->
        case relative(real, root) do
          nil -> false
          parts -> not Enum.any?(parts, &String.starts_with?(&1, "."))
        end
      end)

    in_root? and not in_data_dir?(real)
  end

  # Has the passwords of the installed apps
  defp in_data_dir?(real) do
    case resolve(Application.fetch_env!(:host, Host.Apps)[:data_dir]) do
      {:ok, data_dir} -> relative(real, data_dir) != nil
      {:error, _reason} -> false
    end
  end

  # The parts of the path below the parent, or `nil` when it isn't in there
  defp relative(path, parent) do
    parent = Path.split(parent)
    {start, rest} = path |> Path.split() |> Enum.split(length(parent))
    if start == parent, do: rest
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

    case File.read_link(path) do
      {:ok, "/" <> _ = target} -> resolve(tl(Path.split(target)) ++ rest, "/", links - 1)
      {:ok, target} -> resolve(Path.split(target) ++ rest, real, links - 1)
      {:error, :einval} -> resolve(rest, path, links)
      {:error, reason} -> {:error, reason}
    end
  end
end
