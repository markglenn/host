defmodule HostWeb.ThemeLive do
  use HostWeb, :live_view

  alias Host.Themes

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, active_tab: :themes, page_title: "Themes", themes: Themes.list())}
  end

  # Every page gets the new theme from `HostWeb.Theme`, and so does this one
  @impl true
  def handle_event("choose", %{"id" => id}, socket) do
    case Themes.choose(id) do
      :ok -> {:noreply, socket}
      {:error, :not_found} -> {:noreply, assign(socket, :themes, Themes.list())}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main class="panel flex w-full max-w-[1296px] flex-col gap-5 px-5 py-6 sm:px-7">
      <h1 class="text-[30px] font-semibold leading-tight tracking-[-0.01em]">Themes</h1>
      <div class="grid grid-cols-[repeat(auto-fill,minmax(min(340px,100%),1fr))] gap-4">
        <button
          :for={theme <- @themes}
          id={"theme-#{theme.id}"}
          type="button"
          phx-click="choose"
          phx-value-id={theme.id}
          aria-pressed={to_string(theme.id == @theme.id)}
          class={[
            "card overflow-hidden text-left hover:bg-ink/[.12]",
            theme.id == @theme.id && "ring-2 ring-ink"
          ]}
        >
          <.preview theme={theme} />
          <span class="flex items-center justify-between gap-3 px-5 py-4">
            <span class="min-w-0">
              <span class="block text-lg font-semibold">{theme.name}</span>
              <span class="block text-soft">{theme.tagline}</span>
            </span>
            <span :if={theme.id == @theme.id} class="flex flex-none items-center gap-1 font-medium">
              <.icon name="hero-check-mini" /> In use
            </span>
          </span>
        </button>
      </div>
    </main>
    """
  end

  attr :theme, Themes.Theme, required: true

  defp preview(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      style={HostWeb.Theme.variables(@theme)}
      class="theme-preview flex h-[190px] items-start justify-between gap-4 p-5"
    >
      <span>
        <span class="block text-[40px] font-light leading-none tracking-[-0.03em]">9:41</span>
        <span class="mt-1.5 block text-xs text-label">{@theme.name}</span>
        <span class="mt-4 inline-flex rounded-xl bg-accent px-3 py-1.5 text-xs font-medium text-on-accent">
          Open
        </span>
      </span>
      <span class="glass w-[130px] p-4 text-xs">
        <span class="block text-label">Storage</span>
        <span class="mt-2 block h-2 overflow-hidden rounded-full bg-ink/20">
          <span class="block h-full w-2/3 bg-graph-2" />
        </span>
        <span class="mt-3 flex h-7 items-end gap-1">
          <span
            :for={height <- [40, 65, 50, 90, 70, 100]}
            class="flex-1 bg-graph-1"
            style={"height: #{height}%"}
          />
        </span>
      </span>
    </span>
    """
  end
end
