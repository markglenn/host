defmodule HomeyardWeb.Layouts do
  @moduledoc """
  This module holds different layouts used by your application.

  See the `layouts` directory for all templates available.
  The "root" layout is a skeleton rendered as part of the
  application router. The "app" layout is set as the default
  layout on both `use HomeyardWeb, :controller` and
  `use HomeyardWeb, :live_view`.
  """
  use HomeyardWeb, :html

  embed_templates "layouts/*"

  @doc "Where to read more about Homeyard, for the first visit."
  def about_links(assigns) do
    ~H"""
    <footer class="flex flex-wrap justify-center gap-x-6 text-sm">
      <a
        :for={
          {name, url} <- [
            {"Homepage", "https://homeyardapp.com"},
            {"GitHub", "https://github.com/homeyardapp/homeyard"}
          ]
        }
        href={url}
        target="_blank"
        rel="noopener"
        class="inline-flex min-h-[44px] items-center underline"
      >
        {name}
      </a>
    </footer>
    """
  end

  attr :active, :atom, default: nil

  defp dock(assigns) do
    assigns = assign(assigns, :update, Homeyard.Updates.available())

    ~H"""
    <nav class="dock glass sticky bottom-6 z-10 flex gap-1.5 p-2" aria-label="Main">
      <.dock_link navigate={~p"/"} active={@active == :home} label="Home">
        <path
          d="M5 14L16 5l11 9v12a2 2 0 0 1-2 2h-6v-8h-6v8H7a2 2 0 0 1-2-2z"
          fill="currentColor"
        />
      </.dock_link>
      <.dock_link navigate={~p"/store"} active={@active == :store} label="Store">
        <path d="M6 11h20l-1.500 14a3 3 0 0 1-3 2.600h-11a3 3 0 0 1-3-2.600z" fill="currentColor" />
        <path
          d="M11 14V9.500a5 5 0 0 1 10 0V14"
          fill="none"
          stroke="currentColor"
          stroke-width="2.500"
          stroke-linecap="round"
        />
      </.dock_link>
      <.dock_link navigate={~p"/manage"} active={@active == :manage} label="Manage">
        <rect x="4" y="5" width="24" height="9" rx="3" fill="currentColor" />
        <rect x="4" y="18" width="24" height="9" rx="3" fill="currentColor" />
        <circle cx="9.5" cy="9.5" r="1.8" class="fill-surface" />
        <circle cx="9.5" cy="22.5" r="1.8" class="fill-surface" />
      </.dock_link>
      <.dock_link
        navigate={~p"/settings"}
        active={@active == :settings}
        label="Settings"
        notice={@update && "Homeyard has an update"}
      >
        <path
          transform="scale(1.3333)"
          fill="currentColor"
          fill-rule="evenodd"
          clip-rule="evenodd"
          d="M11.078 2.25c-.917 0-1.699.663-1.85 1.567L9.05 4.889c-.02.12-.115.26-.297.348a7.493 7.493 0 0 0-.986.57c-.166.115-.334.126-.45.083L6.3 5.508a1.875 1.875 0 0 0-2.282.819l-.922 1.597a1.875 1.875 0 0 0 .432 2.385l.84.692c.095.078.17.229.154.43a7.598 7.598 0 0 0 0 1.139c.015.2-.059.352-.153.43l-.841.692a1.875 1.875 0 0 0-.432 2.385l.922 1.597a1.875 1.875 0 0 0 2.282.818l1.019-.382c.115-.043.283-.031.45.082.312.214.641.405.985.57.182.088.277.228.297.35l.178 1.071c.151.904.933 1.567 1.85 1.567h1.844c.916 0 1.699-.663 1.85-1.567l.178-1.072c.02-.12.114-.26.297-.349.344-.165.673-.356.985-.57.167-.114.335-.125.45-.082l1.02.382a1.875 1.875 0 0 0 2.28-.819l.923-1.597a1.875 1.875 0 0 0-.432-2.385l-.84-.692c-.095-.078-.17-.229-.154-.43a7.614 7.614 0 0 0 0-1.139c-.016-.2.059-.352.153-.43l.84-.692c.708-.582.891-1.59.433-2.385l-.922-1.597a1.875 1.875 0 0 0-2.282-.818l-1.02.382c-.114.043-.282.031-.449-.083a7.49 7.49 0 0 0-.985-.57c-.183-.087-.277-.227-.297-.348l-.179-1.072a1.875 1.875 0 0 0-1.85-1.567h-1.843ZM12 15.75a3.75 3.75 0 1 0 0-7.5 3.75 3.75 0 0 0 0 7.5Z"
        />
      </.dock_link>
    </nav>
    """
  end

  attr :navigate, :string, required: true
  attr :active, :boolean, required: true
  attr :label, :string, required: true
  attr :notice, :string, default: nil, doc: "adds a dot, with this text for screen readers"
  slot :inner_block, required: true

  defp dock_link(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      aria-current={@active && "page"}
      class={[
        "relative flex h-16 w-[68px] sm:w-[84px] flex-col items-center justify-center gap-1 rounded-[calc(18px*var(--corner))] text-[13px] font-medium",
        @active && "bg-ink/20"
      ]}
    >
      <svg aria-hidden="true" width="28" height="28" viewBox="0 0 32 32">
        {render_slot(@inner_block)}
      </svg>
      {@label}
      <span :if={@notice} class="absolute right-4 top-2 h-3 w-3 rounded-full bg-warn sm:right-6">
        <span class="sr-only">{@notice}</span>
      </span>
    </.link>
    """
  end
end
