defmodule Homeyard.Themes do
  @moduledoc """
  The themes that Homeyard can have. One is used at a time, on every page.
  """

  require Logger

  alias Homeyard.Settings
  alias Homeyard.Themes.Theme
  alias Phoenix.PubSub

  @topic "themes"
  @setting "theme"
  @default "dusk"

  @doc """
  Sends `{:theme_changed, theme}` when another theme is chosen.
  """
  def subscribe, do: PubSub.subscribe(Homeyard.PubSub, @topic)

  @doc """
  Lists the themes, with the default one first. Invalid ones are logged and left out.
  """
  @spec list() :: [Theme.t()]
  def list do
    for path <- Path.wildcard(Path.join(dir(), "*/")), theme = read(path) do
      theme
    end
    |> Enum.sort_by(&{&1.id != @default, String.downcase(&1.name)})
  end

  @doc """
  The theme that is used. That is the default one when the chosen theme is gone.
  """
  @spec current() :: Theme.t()
  def current do
    id = Settings.get(@setting) || @default
    find(id) || find(@default) || raise "the theme #{@default} is missing or invalid"
  end

  @spec choose(Theme.id()) :: :ok | {:error, :not_found}
  def choose(id) do
    if theme = find(id) do
      :ok = Settings.put(@setting, id)
      PubSub.broadcast(Homeyard.PubSub, @topic, {:theme_changed, theme})
    else
      {:error, :not_found}
    end
  end

  # The id can come from the browser, so it isn't used as a path until it is known
  defp find(id) do
    case File.ls(dir()) do
      {:ok, ids} -> if id in ids, do: read(Path.join(dir(), id))
      {:error, _reason} -> nil
    end
  end

  defp read(path) do
    case Theme.read(path) do
      {:ok, theme} ->
        theme

      {:error, reason} ->
        Logger.error("Invalid theme in #{path}: #{reason}")
        nil
    end
  end

  defp dir, do: Application.app_dir(:homeyard, "priv/themes")
end
