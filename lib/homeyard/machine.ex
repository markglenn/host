defmodule Homeyard.Machine do
  @moduledoc """
  The machine that Homeyard manages, which may not be what it sees itself.

  When Homeyard runs in a container, it only sees the folders that were mounted in
  it, and they can have another path there. Docker needs the paths of the
  machine, so those are used everywhere. They are only converted with `local/1`
  to open them.

  Docker knows how the container's folders are mounted, so that isn't something
  to configure.
  """

  require Logger

  alias Homeyard.Containers.Container
  alias Homeyard.Docker.Client

  @type mount :: %{source: Path.t(), destination: Path.t(), bind: boolean()}

  @doc """
  Whether Homeyard runs in a container.
  """
  @spec container?() :: boolean()
  def container?, do: config(:container, false)

  @doc """
  Where Homeyard can open a path of the machine, if it has access to it.
  """
  @spec local(Path.t()) :: {:ok, Path.t()} | :error
  def local(path), do: convert(path, :source, :destination)

  @doc """
  The path on the machine of what Homeyard has at a path.
  """
  @spec real(Path.t()) :: {:ok, Path.t()} | :error
  def real(path), do: convert(path, :destination, :source)

  @doc """
  The folders and files of the machine that were mounted in Homeyard's container.
  """
  @spec shared() :: {:ok, [Path.t()]} | {:error, String.t()}
  def shared do
    with {:ok, %{mounts: mounts}} <- own_container(),
         do: {:ok, for(%{bind: true, source: source} <- mounts, do: source)}
  end

  @doc """
  Whether a container is the one that Homeyard runs in.
  """
  @spec own_container?(Container.id()) :: boolean()
  def own_container?(id), do: container?() and match?({:ok, %{id: ^id}}, own_container())

  @doc """
  The parts of a path below its parent, or `nil` when it isn't in there.
  """
  @spec relative(Path.t(), Path.t()) :: [String.t()] | nil
  def relative(path, parent) do
    parent = Path.split(parent)
    {start, rest} = path |> Path.split() |> Enum.split(length(parent))
    if start == parent, do: rest
  end

  defp convert(path, from, to) do
    if container?() do
      with {:ok, %{mounts: mounts}} <- own_container(),
           [_ | _] = mounts <- Enum.filter(mounts, &relative(path, &1[from])) do
        # A mount can be inside another one
        mount = Enum.max_by(mounts, &length(Path.split(&1[from])))
        {:ok, Path.join([mount[to] | relative(path, mount[from])])}
      else
        _ -> :error
      end
    else
      {:ok, path}
    end
  end

  # The mounts of a container never change, so they are only read once
  defp own_container do
    key = {__MODULE__, mountinfo_path()}

    with nil <- :persistent_term.get(key, nil) do
      case find_own_container() do
        {:ok, container} ->
          :persistent_term.put(key, {:ok, container})
          {:ok, container}

        {:error, reason} ->
          log_once("Could not find the container that Homeyard runs in: #{reason}")
          {:error, "Homeyard can't tell which folders of this machine it has: #{reason}"}
      end
    end
  end

  # This is tried again for every path
  defp log_once(message) do
    key = {__MODULE__, :logged}

    if :persistent_term.get(key, nil) != message do
      :persistent_term.put(key, message)
      Logger.error(message)
    end
  end

  # Docker mounts these from a folder with the ID of the container. The hostname
  # isn't used, as it is that of the machine on its network.
  @id_files ["/etc/hostname", "/etc/hosts", "/etc/resolv.conf"]

  defp find_own_container do
    with {:ok, mountinfo} <- File.read(mountinfo_path()),
         points = parse_mountinfo(mountinfo),
         id when id != nil <- Enum.find_value(@id_files, &container_id(points[&1])),
         {:ok, %{"Id" => ^id, "Mounts" => mounts}} <- Client.get_container(id),
         mounts = Enum.map(mounts, &mount/1),
         true <- own_mounts?(mounts, points) do
      {:ok, %{id: id, mounts: mounts}}
    else
      false -> {:error, "Docker describes another container"}
      nil -> {:error, "its container has no ID"}
      {:ok, _response} -> {:error, "Docker doesn't know its container"}
      {:error, _reason} -> {:error, "Docker can't be reached"}
    end
  end

  # What is mounted at each path, as its path on the disk that it is from
  defp parse_mountinfo(mountinfo) do
    for line <- String.split(mountinfo, "\n", trim: true),
        [_id, _parent, _device, root, point | _] <- [String.split(line, " ")],
        into: %{},
        do: {point |> unescape() |> normalize(), unescape(root)}
  end

  # What comes before it depends on where Docker keeps its data
  defp container_id(nil), do: nil

  defp container_id(root) do
    case Regex.run(~r"/containers/([0-9a-f]{64})/[^/]+\z", root) do
      [_, id] -> id
      nil -> nil
    end
  end

  defp mount(%{"Source" => source, "Destination" => destination} = mount),
    do: %{source: source, destination: destination, bind: mount["Type"] == "bind"}

  # The ID is that of another container when they share a network. That one could
  # have any folders, so everything it has must also be mounted here. The socket
  # is always there, as this was asked with it.
  defp own_mounts?(mounts, points) do
    destinations = Enum.map(mounts, &normalize(&1.destination))

    Enum.any?(destinations, &relative(normalize(Client.socket_path()), &1)) and
      Enum.all?(destinations, &Map.has_key?(points, &1))
  end

  # The kernel writes a space as \040
  defp unescape(text),
    do: Regex.replace(~r/\\([0-7]{3})/, text, fn _, code -> <<String.to_integer(code, 8)>> end)

  # A link in every distribution
  defp normalize("/var/run" <> rest), do: "/run" <> rest
  defp normalize(path), do: path

  defp mountinfo_path, do: config(:mountinfo, "/proc/self/mountinfo")

  defp config(key, default),
    do: :homeyard |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
end
