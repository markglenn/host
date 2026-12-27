defmodule Host.Apps.Mounts do
  @moduledoc """
  Connects folders of this machine to the folders in an app.

  The Compose file is the only record of them. It must be one that was
  generated, which is JSON with a single service named `server`.

  A folder in an app is written like Compose does: `/music`, or `/music:ro` when
  the app only reads it.
  """

  @typedoc "Folders of this machine, by the folder in the app"
  @type t :: %{String.t() => Path.t()}

  @spec target(String.t()) :: String.t()
  def target(folder), do: String.replace_suffix(folder, ":ro", "")

  def read_only?(folder), do: String.ends_with?(folder, ":ro")

  @doc """
  The Docker volume for a folder that the app can't do without.
  """
  @spec volume(String.t()) :: String.t()
  def volume(folder),
    do: folder |> target() |> String.trim("/") |> String.replace(~r/[^a-zA-Z0-9_.-]/, "-")

  @doc """
  Changes which folders are connected. The others are put back in their volume,
  if they have one.
  """
  @spec connect(String.t(), [String.t()], t()) :: String.t()
  def connect(compose, folders, mounts) do
    compose = Jason.decode!(compose)
    volumes = compose["volumes"] || %{}

    connected =
      Enum.flat_map(folders, fn folder ->
        source = mounts[target(folder)]

        cond do
          source -> [bind(source, folder)]
          Map.has_key?(volumes, volume(folder)) -> ["#{volume(folder)}:#{target(folder)}"]
          true -> []
        end
      end)

    # Such as the one for /config
    others =
      Enum.reject(compose["services"]["server"]["volumes"] || [], fn mount ->
        mount_target(mount) in Enum.map(folders, &target/1)
      end)

    compose
    |> put_in(["services", "server", "volumes"], others ++ connected)
    |> Jason.encode!(pretty: true)
  end

  @spec connected(String.t()) :: t()
  def connected(compose) do
    case Jason.decode(compose) do
      {:ok, %{"services" => %{"server" => server}}} ->
        for %{"source" => source, "target" => target} <- server["volumes"] || [],
            into: %{},
            do: {target, String.replace(source, "$$", "$")}

      _ ->
        %{}
    end
  end

  defp bind(source, folder) do
    %{
      type: "bind",
      # Compose would replace it by a variable
      source: String.replace(source, "$", "$$"),
      target: target(folder),
      read_only: read_only?(folder),
      # Fail instead of writing to an empty folder, such as when a disk is missing
      bind: %{create_host_path: false}
    }
  end

  defp mount_target(%{"target" => target}), do: target
  defp mount_target(mount), do: mount |> String.split(":") |> Enum.at(1)
end
