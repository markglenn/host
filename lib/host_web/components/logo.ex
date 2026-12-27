defmodule HostWeb.Logo do
  @moduledoc """
  The logo of Host, in the text color of the theme.
  """
  use Phoenix.Component

  attr :class, :string, default: nil

  def logo(assigns) do
    ~H"""
    <svg viewBox="24 22 287 80" role="img" aria-label="Host" class={@class}>
      <g transform="translate(20 19) scale(0.72)">
        <g stroke-linejoin="round" stroke-linecap="round">
          <path d="M64 10 112 36 64 62 16 36Z" fill="#3B82F6" />
          <path d="M16 55 64 81 112 55" fill="none" stroke="currentColor" stroke-width="12" />
          <path d="M16 76 64 102 112 76" fill="none" stroke="currentColor" stroke-width="12" />
        </g>
      </g>
      <g transform="translate(126 38) scale(0.88)" fill="currentColor">
        <g transform="translate(0,0)"><path d="M0 0H9V19H35V0H44V50H35V28H9V50H0Z" /></g><g transform="translate(54,0)">
          <path
            fill-rule="evenodd"
            d="M22 0C8 0 0 8 0 25S8 50 22 50 44 42 44 25 36 0 22 0ZM22 9C30 9 35 14 35 25S30 41 22 41 9 36 9 25 14 9 22 9Z"
          />
        </g><g transform="translate(108,0)">
          <path d="M42 1H8C3 1 0 5 0 11V18C0 24 4 27 10 29L31 35C34 36 35 37 35 40V41H1V50H36C42 50 44 46 44 40V33C44 27 40 24 34 22L13 16C10 15 9 14 9 11V10H42Z" />
        </g><g transform="translate(162,0)"><path d="M0 0H44V9H27V50H17V9H0Z" /></g>
      </g>
    </svg>
    """
  end
end
