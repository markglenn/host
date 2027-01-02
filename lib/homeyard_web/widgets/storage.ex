defmodule HomeyardWeb.Widgets.Storage do
  @moduledoc false
  use HomeyardWeb.Widget

  import HomeyardWeb.ContainerLive.Components, only: [format_bytes: 1]

  @impl true
  def name, do: "Storage"

  @impl true
  def size, do: :wide

  @impl true
  def available?(assigns), do: assigns.metrics.storage != nil

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :storage, assigns.metrics.storage)

    ~H"""
    <section class="glass px-6 py-[22px]">
      <h2 class="text-[15px] font-medium text-label">Storage</h2>
      <div class="mt-0.5 text-[32px] font-medium leading-[1.4] tracking-[-0.01em]">
        {format_bytes(@storage.free)} free
      </div>
      <div class="my-3.5 h-3 overflow-hidden rounded-md bg-ink/20">
        <div
          class="h-full bg-graph-2"
          style={"width: #{Float.round(100 * @storage.used / @storage.total, 1)}%"}
        />
      </div>
      <div class="flex flex-wrap gap-x-[18px] gap-y-1 text-sm">
        <span class="inline-flex items-center gap-[7px]">
          <span aria-hidden="true" class="h-[9px] w-[9px] rounded-full bg-graph-2" />
          Used {format_bytes(@storage.used)}
        </span>
        <span class="inline-flex items-center gap-[7px]">
          <span aria-hidden="true" class="h-[9px] w-[9px] rounded-full bg-ink/40" />
          Total {format_bytes(@storage.total)}
        </span>
      </div>
    </section>
    """
  end
end
