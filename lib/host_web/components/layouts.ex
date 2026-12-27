defmodule HostWeb.Layouts do
  @moduledoc """
  This module holds different layouts used by your application.

  See the `layouts` directory for all templates available.
  The "root" layout is a skeleton rendered as part of the
  application router. The "app" layout is set as the default
  layout on both `use HostWeb, :controller` and
  `use HostWeb, :live_view`.
  """
  use HostWeb, :html

  embed_templates "layouts/*"

  attr :active, :atom, default: nil

  defp dock(assigns) do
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
      <.dock_link navigate={~p"/containers"} active={@active == :manage} label="Manage">
        <rect x="4" y="5" width="24" height="9" rx="3" fill="currentColor" />
        <rect x="4" y="18" width="24" height="9" rx="3" fill="currentColor" />
        <circle cx="9.5" cy="9.5" r="1.8" class="fill-surface" />
        <circle cx="9.5" cy="22.5" r="1.8" class="fill-surface" />
      </.dock_link>
      <.dock_link navigate={~p"/themes"} active={@active == :themes} label="Themes">
        <path
          d="M16 4a12 12 0 1 0 0 24c2.200 0 2.900-1.500 2.200-3.100-.8-1.900.4-3.900 2.600-3.900H24a4 4 0 0 0 4-4C28 9.700 22.600 4 16 4z"
          fill="currentColor"
        />
        <circle cx="10" cy="16" r="1.900" class="fill-surface" />
        <circle cx="13.500" cy="10.500" r="1.900" class="fill-surface" />
        <circle cx="20" cy="10.500" r="1.900" class="fill-surface" />
      </.dock_link>
    </nav>
    """
  end

  attr :navigate, :string, required: true
  attr :active, :boolean, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp dock_link(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      aria-current={@active && "page"}
      class={[
        "flex h-16 w-[68px] sm:w-[84px] flex-col items-center justify-center gap-1 rounded-[calc(18px*var(--corner))] text-[13px] font-medium",
        @active && "bg-ink/20"
      ]}
    >
      <svg aria-hidden="true" width="28" height="28" viewBox="0 0 32 32">
        {render_slot(@inner_block)}
      </svg>
      {@label}
    </.link>
    """
  end
end
