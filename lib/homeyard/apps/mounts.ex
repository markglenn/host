defmodule Homeyard.Apps.Mounts do
  @moduledoc """
  Connects folders of this machine to the folders in an app.

  The Compose file is the only record of them. Only the service named `server` is
  changed. A folder can replace a volume there. What it replaced is kept in that
  file under `x-homeyard-folders`, which Compose ignores, to go back to it.

  A file that needs no change stays as it is. Others are written as JSON, which
  YAML has as a part of it.
  """

  @original "x-homeyard-folders"
  @path ~r{\A(/[\w.-]+)+\z}

  @typedoc "Folders of this machine, by the folder in the app"
  @type t :: %{String.t() => Path.t()}

  @typedoc """
  A folder in an app. One with `data` has the app's own files, which have to be
  moved along when another folder is picked after installing it. The `standard` one of
  the user is filled in when installing it.
  """
  @type folder :: %{
          path: String.t(),
          description: String.t() | nil,
          read_only: boolean(),
          data: boolean(),
          standard: Homeyard.Folders.standard() | nil
        }

  @doc """
  Reads a folder from a manifest. That is a map with its `path`, or only a path
  as Compose has it: `/music`, or `/music:ro` when the app only reads it.
  """
  @spec folder(term()) :: {:ok, folder()} | :error
  def folder(path) when is_binary(path) do
    folder(%{
      "path" => String.replace_suffix(path, ":ro", ""),
      "read_only" => String.ends_with?(path, ":ro")
    })
  end

  def folder(%{"path" => path} = folder) when is_binary(path) do
    description = folder["description"]

    if path =~ @path and (is_nil(description) or is_binary(description)) do
      {:ok,
       %{
         path: path,
         description: description,
         read_only: folder["read_only"] == true,
         data: folder["data"] == true,
         standard: standard(folder)
       }}
    else
      :error
    end
  end

  def folder(_folder), do: :error

  @standard %{
    "files" => :files,
    "photos" => :photos,
    "movies" => :movies,
    "shows" => :shows,
    "music" => :music,
    "documents" => :documents
  }

  # How images name them, as those of LinuxServer.io don't say what they are for
  @names Map.merge(Map.delete(@standard, "files"), %{
           "films" => :movies,
           "pictures" => :photos,
           "series" => :shows,
           "tv" => :shows,
           "tvshows" => :shows
         })

  defp standard(%{"standard" => name}), do: if(is_binary(name), do: @standard[name])
  # Apps that manage their own files, such as Immich, don't want others to change them
  defp standard(%{"data" => true}), do: nil
  defp standard(%{"path" => path}), do: @names[path |> Path.basename() |> String.downcase()]

  @doc """
  The Docker volume for a folder that an app of LinuxServer.io can't do without.
  """
  @spec volume(String.t()) :: String.t()
  def volume(path), do: path |> String.trim("/") |> String.replace(~r/[^a-zA-Z0-9_.-]/, "-")

  @doc """
  Changes which folders are connected. The others are put back in their volume,
  if they have one.
  """
  @spec connect(String.t(), [folder()], t()) :: String.t()
  def connect(text, folders, mounts) do
    current = YamlElixir.read_from_string!(text)
    {replaced, compose} = Map.pop(current, @original, %{})
    server = compose["services"]["server"]
    existing = server["volumes"] || []

    originals =
      for %{path: path} <- folders,
          original =
            replaced[path] || Enum.find(existing, &(target(&1) == path and not bind?(&1))) ||
              unused_volume(compose, path),
          into: %{},
          do: {path, original}

    new =
      for %{path: path} = folder <- folders,
          mount = if(mounts[path], do: bind(mounts[path], folder), else: originals[path]),
          into: %{},
          do: {path, mount}

    paths = Enum.map(folders, & &1.path)
    there = Enum.map(existing, &target/1)

    # In the same order, so a file without a change can be seen as such
    volumes =
      Enum.flat_map(existing, fn mount ->
        path = target(mount)
        if path in paths, do: List.wrap(new[path]), else: [mount]
      end) ++ for path <- paths, path not in there, mount = new[path], do: mount

    server =
      if volumes == [],
        do: Map.delete(server, "volumes"),
        else: Map.put(server, "volumes", volumes)

    originals = Map.filter(originals, fn {path, _original} -> mounts[path] end)
    compose = put_in(compose, ["services", "server"], server)
    compose = if originals == %{}, do: compose, else: Map.put(compose, @original, originals)

    if compose == current, do: text, else: Jason.encode!(compose, pretty: true)
  end

  @spec connected(String.t()) :: t()
  def connected(text) do
    case YamlElixir.read_from_string(text) do
      {:ok, %{"services" => %{"server" => %{"volumes" => [_ | _] = volumes}}}} ->
        for %{"source" => source, "target" => target} = mount <- volumes,
            bind?(mount),
            into: %{},
            do: {target, String.replace(source, "$$", "$")}

      _ ->
        %{}
    end
  end

  @doc """
  The volume that the server has for a path, by its name in the file.
  """
  @spec volume_at(String.t(), String.t()) :: String.t() | nil
  def volume_at(text, path) do
    mounts = YamlElixir.read_from_string!(text)["services"]["server"]["volumes"] || []
    mount = Enum.find(mounts, &(target(&1) == path and not bind?(&1)))
    mount && source(mount)
  end

  @doc """
  The volumes that connected folders replaced, by the folder in the app.
  """
  @spec replaced(String.t()) :: %{String.t() => String.t()}
  def replaced(text) do
    for {path, mount} when mount != nil <- YamlElixir.read_from_string!(text)[@original] || %{},
        into: %{},
        do: {path, source(mount)}
  end

  defp bind(source, folder) do
    %{
      "type" => "bind",
      # Compose would replace it by a variable
      "source" => String.replace(source, "$", "$$"),
      "target" => folder.path,
      "read_only" => folder.read_only,
      # Fail instead of writing to an empty folder, such as when a disk is missing
      "bind" => %{"create_host_path" => false}
    }
  end

  # Files from before `x-homeyard-folders` only have the volume that was replaced.
  # One that something uses is for something else, such as a database.
  defp unused_volume(compose, path) do
    name = volume(path)

    used =
      for {_name, service} <- compose["services"],
          mount <- service["volumes"] || [],
          do: source(mount)

    if is_map_key(compose["volumes"] || %{}, name) and name not in used, do: "#{name}:#{path}"
  end

  defp bind?(mount), do: is_map(mount) and mount["type"] == "bind"

  defp source(%{} = mount), do: mount["source"]
  defp source(mount), do: mount |> String.split(":") |> hd()

  defp target(%{} = mount), do: mount["target"]
  defp target(mount), do: mount |> String.split(":") |> Enum.at(1)
end
