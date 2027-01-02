defmodule HomeyardWeb.Widget do
  @moduledoc """
  A part of the home screen that can be moved and removed, see `Homeyard.Home`.

  Every widget gets the same assigns from `HomeyardWeb.HomeLive`, which also handles
  its events. Those that aren't a module are in `custom`, see `Homeyard.Widgets`.
  """
  use Phoenix.Component

  alias HomeyardWeb.Widgets

  @callback name() :: String.t()

  @doc "A small widget takes half of the width of its area."
  @callback size() :: :small | :wide

  @doc "Whether there is something to show, as not every machine can measure everything."
  @callback available?(assigns :: map()) :: boolean()

  @doc "Whether it has something to change while the home screen is edited."
  @callback editable?() :: boolean()

  @callback render(assigns :: map()) :: Phoenix.LiveView.Rendered.t()

  @modules %{
    "clock" => Widgets.Clock,
    "apps" => Widgets.Apps,
    "storage" => Widgets.Storage,
    "cpu" => Widgets.Cpu,
    "memory" => Widgets.Memory,
    "attention" => Widgets.Attention
  }

  defmacro __using__(_opts) do
    quote do
      use HomeyardWeb, :html
      @behaviour HomeyardWeb.Widget

      @impl true
      def available?(_assigns), do: true

      @impl true
      def editable?, do: false

      defoverridable available?: 1, editable?: 0
    end
  end

  def custom?(id), do: not is_map_key(@modules, id)

  # A widget may have been deleted on another page just now
  def name(id, custom) do
    case @modules do
      %{^id => module} -> module.name()
      _ -> if view = custom[id], do: view.title, else: "This widget"
    end
  end

  def size(id, custom) do
    case @modules do
      %{^id => module} -> module.size()
      _ -> if view = custom[id], do: view.size, else: :wide
    end
  end

  def available?(id, assigns) do
    case @modules do
      %{^id => module} -> module.available?(assigns)
      _ -> is_map_key(assigns.custom, id)
    end
  end

  def editable?(id) do
    case @modules do
      %{^id => module} -> module.editable?()
      _ -> false
    end
  end

  attr :id, :string, required: true
  attr :clock, :string, required: true
  attr :containers, :list, required: true
  attr :docker_error, :boolean, required: true
  attr :host, :string, required: true
  attr :metrics, :map, required: true
  attr :cpu_history, :list, required: true
  attr :memory_history, :list, required: true
  attr :custom, :map, required: true
  attr :apps, Homeyard.Home.Apps, required: true
  attr :editing, :boolean, required: true

  def widget(%{id: id} = assigns) do
    case @modules do
      %{^id => module} -> module.render(assigns)
      _ -> assigns.custom[id] |> Map.put(:__changed__, nil) |> Widgets.Custom.card()
    end
  end
end
