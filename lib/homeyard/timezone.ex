defmodule Homeyard.Timezone do
  @moduledoc """
  The timezone that apps get, unless another one is chosen for an app.

  It is that of the machine until one is chosen in the settings.
  """

  alias Homeyard.Machine
  alias Homeyard.Settings

  @setting "timezone"

  # The names in `zone.tab` of tzdata, and UTC. The image of Homeyard has no tzdata
  @path Path.expand("../../priv/timezones.txt", __DIR__)
  @external_resource @path
  @names @path |> File.read!() |> String.split("\n", trim: true)

  @doc """
  The timezone for new apps.
  """
  @spec get() :: String.t()
  def get, do: chosen() || machine()

  @doc """
  The one that was chosen in the settings, if any.
  """
  @spec chosen() :: String.t() | nil
  def chosen do
    case Settings.get(@setting) do
      "" -> nil
      name -> name
    end
  end

  @doc """
  Chooses a timezone. An empty one goes back to that of the machine.
  """
  @spec put(String.t()) :: :ok | {:error, :not_found}
  def put(name) do
    if name in ["", chosen() | @names],
      do: Settings.put(@setting, name),
      else: {:error, :not_found}
  end

  @doc """
  The timezone of the machine.
  """
  @spec machine() :: String.t()
  def machine do
    with {:ok, localtime} <- Machine.local("/etc/localtime"),
         {:ok, path} <- File.read_link(localtime),
         [_, zone] <- Regex.run(~r{zoneinfo/([\w+/-]+)\z}, path) do
      zone
    else
      _ -> System.get_env("TZ") || "Etc/UTC"
    end
  end

  @doc """
  The timezones to choose from in a `select`, by the part of the world.

  The current one is added when it isn't in the list, such as an older name.
  """
  @spec options(String.t() | nil) :: [{String.t(), [{String.t(), String.t()}]}]
  def options(current) do
    other = if current in [nil, "" | @names], do: [], else: [{current, current}]
    {utc, places} = Enum.split_with(@names, &(&1 == "Etc/UTC"))

    regions =
      places
      |> Enum.group_by(&(&1 |> String.split("/") |> hd()), &{place(&1), &1})
      |> Enum.sort()

    regions ++ [{"Other", Enum.map(utc, &{"UTC", &1}) ++ other}]
  end

  # Without the region, so typing a name in the list finds it
  defp place(name) do
    [_region, place] = String.split(name, "/", parts: 2)
    String.replace(place, "_", " ")
  end
end
