defmodule Homeyard.Home.Apps do
  @moduledoc """
  The order of the apps on the home screen, and which of them are hidden.

  Apps that aren't in the order, such as new ones, come after the others, by name.
  Those that are gone keep their place, as an update also removes them for a while.
  """

  alias Homeyard.Containers.Container
  alias Homeyard.Settings
  alias Phoenix.PubSub

  defstruct order: [], hidden: []

  @typedoc "Stays the same when an app is updated, unlike the id of its container"
  @type key :: String.t()
  @type t :: %__MODULE__{order: [key()], hidden: [key()]}

  @topic "home"
  @setting "home_apps"

  @spec get() :: t()
  def get do
    with json when json != nil <- Settings.get(@setting),
         {:ok, %{"order" => order, "hidden" => hidden}} when is_list(order) and is_list(hidden) <-
           Jason.decode(json) do
      %__MODULE__{order: order, hidden: hidden}
    else
      _ -> %__MODULE__{}
    end
  end

  @spec key(Container.t()) :: key()
  def key(container) do
    case Container.compose_service(container) do
      # Names can't have a slash
      {project, service, "1"} -> "#{project}/#{service}"
      {project, service, number} -> "#{project}/#{service}/#{number}"
      nil -> container.name
    end
  end

  @doc """
  The apps that are shown in their order, and those that are hidden.
  """
  @spec arrange([Container.t()], t()) :: {[Container.t()], [Container.t()]}
  def arrange(containers, apps) do
    places = apps.order |> Enum.with_index() |> Map.new()

    containers
    |> Enum.reject(&Container.helper?/1)
    |> Enum.sort_by(&{places[key(&1)] || map_size(places), String.downcase(&1.name)})
    |> Enum.split_with(&(key(&1) not in apps.hidden))
  end

  @doc """
  Moves an app to a place among the ones that are shown, which are given in their
  current order.
  """
  @spec move(key(), integer(), [key()]) :: t()
  def move(key, index, shown) do
    apps = get()

    if key in shown do
      others = List.delete(shown, key)
      rest = List.delete(Enum.uniq(apps.order ++ shown), key)

      # Next to the same app as on the screen, as there can be hidden ones in between
      place =
        case Enum.at(others, max(index, 0)) do
          nil -> length(rest)
          next -> Enum.find_index(rest, &(&1 == next))
        end

      put(%{apps | order: List.insert_at(rest, place, key)})
    else
      apps
    end
  end

  @spec shift(key(), :left | :right, [key()]) :: t()
  def shift(key, direction, shown) do
    index = Enum.find_index(shown, &(&1 == key)) || 0
    move(key, if(direction == :left, do: index - 1, else: index + 1), shown)
  end

  @spec hide(key()) :: t()
  def hide(key) do
    apps = get()
    put(%{apps | hidden: Enum.uniq(apps.hidden ++ [key])})
  end

  @spec show(key()) :: t()
  def show(key) do
    apps = get()
    put(%{apps | hidden: List.delete(apps.hidden, key)})
  end

  @spec reset() :: t()
  def reset, do: put(%__MODULE__{})

  # Goes to those that use `Homeyard.Home.subscribe/0`
  defp put(apps) do
    :ok = Settings.put(@setting, Jason.encode!(Map.from_struct(apps)))
    PubSub.broadcast_from(Homeyard.PubSub, self(), @topic, {:home_apps_changed, apps})
    apps
  end
end
