defmodule HomeyardWeb.Widgets.Attention do
  @moduledoc false
  use HomeyardWeb.Widget

  import HomeyardWeb.ContainerLive.Components, only: [problem_text: 1]

  alias Homeyard.Containers.Container

  @impl true
  def name, do: "Needs attention"

  @impl true
  def size, do: :wide

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :problems, Enum.filter(assigns.containers, &Container.problem/1))

    ~H"""
    <section class="glass px-6 pb-3 pt-[22px]">
      <h2 class="mb-1.5 text-[15px] font-medium text-label">Needs attention</h2>
      <p :if={@docker_error} class="pb-2.5">Can't reach Docker</p>
      <p :if={@problems == [] and not @docker_error} class="pb-2.5">Nothing right now</p>
      <div class="divide-y divide-ink/20">
        <.link
          :for={container <- @problems}
          navigate={~p"/manage/#{container.id}"}
          class="flex min-h-[60px] items-center justify-between gap-3 py-2"
        >
          <% {title, text} = problem_text(container) %>
          <span class="min-w-0">
            <span class="block font-semibold [overflow-wrap:anywhere]">{title}</span>
            <span class="block text-sm text-label">{text}</span>
          </span>
          <.icon name="hero-chevron-right-mini" class="flex-none" />
        </.link>
      </div>
    </section>
    """
  end
end
