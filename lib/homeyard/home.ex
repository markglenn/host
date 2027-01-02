defmodule Homeyard.Home do
  @moduledoc """
  Which widgets are on the home screen, and where.

  There are two areas, each with its widgets in order. On a narrow screen the
  side comes below the main one.
  """

  alias Homeyard.Settings
  alias Homeyard.Widgets
  alias Phoenix.PubSub

  @type widget :: String.t()
  @type area :: :main | :side
  @type layout :: %{main: [widget()], side: [widget()]}

  @topic "home"
  @setting "home"

  # This has every widget that is part of Homeyard
  @default %{
    main: ["clock", "apps"],
    side: ["storage", "cpu", "memory", "attention"]
  }

  @widgets @default.main ++ @default.side

  @doc """
  Sends `{:home_changed, layout}`, or `{:home_apps_changed, apps}` from
  `Homeyard.Home.Apps`, when it is changed by another process.
  """
  def subscribe, do: PubSub.subscribe(Homeyard.PubSub, @topic)

  @spec layout() :: layout()
  def layout do
    known = known()

    with json when json != nil <- Settings.get(@setting),
         {:ok, %{"main" => main, "side" => side}} when is_list(main) and is_list(side) <-
           Jason.decode(json) do
      # A widget may be gone in this version of Homeyard
      main = main |> Enum.filter(&(&1 in known)) |> Enum.uniq()
      side = side |> Enum.filter(&(&1 in known)) |> Enum.uniq()
      %{main: main, side: side -- main}
    else
      _ -> @default
    end
  end

  @doc """
  The widgets that aren't on the home screen.
  """
  @spec unused(layout()) :: [widget()]
  def unused(layout), do: known() -- (layout.main ++ layout.side)

  defp known, do: @widgets ++ Enum.map(Widgets.list(), & &1.id)

  @doc """
  Moves a widget to a place in an area. One that isn't used yet is added there.
  """
  @spec move(widget(), area(), integer()) :: layout()
  def move(widget, area, index) when area in [:main, :side] do
    index = max(index, 0)
    layout = layout()

    # It may have been deleted on another page
    if widget in known(),
      do:
        layout |> delete(widget) |> Map.update!(area, &List.insert_at(&1, index, widget)) |> put(),
      else: layout
  end

  @doc """
  Moves a widget one place up or down, or to the end of the other area.
  """
  @spec shift(widget(), :up | :down | :across) :: layout()
  def shift(widget, direction) do
    layout = layout()
    area = if widget in layout.main, do: :main, else: :side
    index = Enum.find_index(layout[area], &(&1 == widget))

    case direction do
      _ when is_nil(index) -> layout
      :up -> move(widget, area, index - 1)
      :down -> move(widget, area, index + 1)
      :across -> if area == :main, do: add(widget, :side), else: add(widget, :main)
    end
  end

  @doc """
  Adds a widget at the end of the area where it is by default.
  """
  @spec add(widget()) :: layout()
  def add(widget), do: add(widget, if(widget in @default.main, do: :main, else: :side))

  defp add(widget, area), do: move(widget, area, length(layout()[area]))

  @spec remove(widget()) :: layout()
  def remove(widget), do: layout() |> delete(widget) |> put()

  @spec reset() :: layout()
  def reset, do: put(@default)

  defp delete(layout, widget),
    do: Map.new(layout, fn {area, widgets} -> {area, List.delete(widgets, widget)} end)

  defp put(layout) do
    :ok = Settings.put(@setting, Jason.encode!(layout))
    PubSub.broadcast_from(Homeyard.PubSub, self(), @topic, {:home_changed, layout})
    layout
  end
end
