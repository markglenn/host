defmodule HomeyardWeb.Widgets.Cpu do
  @moduledoc false
  use HomeyardWeb.Widget

  import HomeyardWeb.Widgets.Graph

  @impl true
  def name, do: "CPU"

  @impl true
  def size, do: :small

  @impl true
  def available?(assigns), do: assigns.metrics.cpu_times != nil

  @impl true
  def render(assigns) do
    ~H"""
    <.graph
      title="CPU"
      value={if cpu = List.last(@cpu_history), do: "#{round(cpu)}%", else: "–"}
      history={@cpu_history}
      max={max(Enum.max(@cpu_history, fn -> 0 end) * 1.2, 20)}
      class="text-graph-1"
    />
    """
  end
end
