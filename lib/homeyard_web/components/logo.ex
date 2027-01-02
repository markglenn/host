defmodule HomeyardWeb.Logo do
  @moduledoc """
  The logo of Homeyard, in the text color of the theme.
  """
  use Phoenix.Component

  attr :class, :string, default: nil

  def logo(assigns) do
    ~H"""
    <svg viewBox="24 22 468 80" role="img" aria-label="Homeyard" class={@class}>
      <g transform="translate(20 19) scale(0.72)">
        <g stroke-linejoin="round" stroke-linecap="round">
          <path d="M64 10 112 36 64 62 16 36Z" fill="#3B82F6" />
          <path d="M16 55 64 81 112 55" fill="none" stroke="currentColor" stroke-width="12" />
          <path d="M16 76 64 102 112 76" fill="none" stroke="currentColor" stroke-width="12" />
        </g>
      </g>
      <g transform="translate(126 38) scale(0.88)" fill="currentColor">
        <g transform="translate(0,0)">
          <path
            fill-rule="evenodd"
            d="M0 0H9V19H35V0H44V50H35V28H9V50H0Z"
          />
        </g>
        <g transform="translate(54,0)">
          <path
            fill-rule="evenodd"
            d="M22 0C8 0 0 8 0 25S8 50 22 50 44 42 44 25 36 0 22 0ZM22 9C30 9 35 14 35 25S30 41 22 41 9 36 9 25 14 9 22 9Z"
          />
        </g>
        <g transform="translate(108,0)">
          <path
            fill-rule="evenodd"
            d="M0 50V0H10L25 24 40 0H50V50H41V16L25 40 9 16V50Z"
          />
        </g>
        <g transform="translate(168,0)">
          <path
            fill-rule="evenodd"
            d="M0 0H40V9H9V20H36V29H9V41H40V50H0Z"
          />
        </g>
        <g transform="translate(215,0)">
          <path
            fill-rule="evenodd"
            d="M0 0H11L23 20 35 0H46L27.5 30V50H18.5V30Z"
          />
        </g>
        <g transform="translate(257,0)">
          <path
            fill-rule="evenodd"
            d="M19 0H29L48 50H38L33.8 38H14.2L10 50H0ZM24 10 17.3 29.5H30.7Z"
          />
        </g>
        <g transform="translate(313,0)">
          <path
            fill-rule="evenodd"
            d="M0 0H32C40 0 44 5 44 13V17C44 24 41 28 35 30L45 50H35L26 31H9V50H0ZM9 9V22H31C34 22 35 20 35 17V14C35 11 34 9 31 9Z"
          />
        </g>
        <g transform="translate(368,0)">
          <path
            fill-rule="evenodd"
            d="M0 0H24C37 0 44 9 44 25S37 50 24 50H0ZM9 9V41H23C31 41 35 36 35 25S31 9 23 9Z"
          />
        </g>
      </g>
    </svg>
    """
  end
end
