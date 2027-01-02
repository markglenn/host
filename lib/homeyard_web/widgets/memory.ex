defmodule HomeyardWeb.Widgets.Memory do
  @moduledoc false
  use HomeyardWeb.Widget

  import HomeyardWeb.ContainerLive.Components, only: [format_bytes: 1]
  import HomeyardWeb.Widgets.Graph

  @impl true
  def name, do: "Memory"

  @impl true
  def size, do: :small

  @impl true
  def available?(assigns), do: assigns.metrics.memory != nil

  @impl true
  def render(assigns) do
    ~H"""
    <.graph
      title="Memory"
      value={format_bytes(@metrics.memory.used)}
      history={@memory_history}
      max={100}
      class="text-graph-2"
    />
    """
  end
end
