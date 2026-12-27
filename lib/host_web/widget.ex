defmodule HostWeb.Widget do
  @moduledoc """
  A part of the home screen that can be moved and removed, see `Host.Home`.

  Every widget gets the same assigns from `HostWeb.HomeLive`, which also handles
  its events.
  """
  use Phoenix.Component

  alias HostWeb.Widgets

  @callback name() :: String.t()

  @doc "A small widget takes half of the width of its area."
  @callback size() :: :small | :wide

  @doc "Whether there is something to show, as not every machine can measure everything."
  @callback available?(assigns :: map()) :: boolean()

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
      use HostWeb, :html
      @behaviour HostWeb.Widget

      @impl true
      def available?(_assigns), do: true
      defoverridable available?: 1
    end
  end

  def name(id), do: module(id).name()
  def size(id), do: module(id).size()
  def available?(id, assigns), do: module(id).available?(assigns)

  attr :id, :string, required: true
  attr :clock, :string, required: true
  attr :containers, :list, required: true
  attr :docker_error, :boolean, required: true
  attr :host, :string, required: true
  attr :metrics, :map, required: true
  attr :cpu_history, :list, required: true
  attr :memory_history, :list, required: true

  def widget(assigns), do: module(assigns.id).render(assigns)

  defp module(id), do: Map.fetch!(@modules, id)
end
