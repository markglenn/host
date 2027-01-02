defmodule HomeyardWeb.AppIcon do
  @moduledoc """
  The icon of an app on the home screen.

  Well-known apps have their own artwork, picked by image name. Any other app
  gets its logo, or its first letter on a color that stays the same for its name.
  """
  use Phoenix.Component

  @apps [
    {"jellyfin", :jellyfin},
    {"home-assistant", :home_assistant},
    {"homeassistant", :home_assistant},
    {"immich-server", :immich},
    # Its id in the catalog
    {"immich", :immich},
    {"pihole", :pihole},
    {"vaultwarden", :vaultwarden},
    {"uptime-kuma", :uptime_kuma},
    {"gitea", :gitea}
  ]

  @gradients [
    "linear-gradient(160deg, #9a6bff, #4b2fc0)",
    "linear-gradient(160deg, #4cc3f7, #0b6fc2)",
    "linear-gradient(160deg, #ff6b5e, #a8122b)",
    "linear-gradient(160deg, #42597e, #14213d)",
    "linear-gradient(160deg, #4fdc9a, #08805c)",
    "linear-gradient(160deg, #ffc56b, #d8641a)"
  ]

  attr :name, :string, required: true
  attr :image, :string, required: true
  attr :logo, :string, default: nil, doc: "the address of a logo"
  attr :dimmed, :boolean, default: false, doc: "shows the app as not running"
  attr :alert, :boolean, default: false, doc: "adds a badge for an app with a problem"

  def app_icon(assigns) do
    app = identify(assigns.image)
    logo = if is_nil(app), do: assigns.logo
    background = if logo, do: "#f4f7fb", else: background(app, assigns.name)
    assigns = assign(assigns, app: app, logo: logo, background: background)

    ~H"""
    <span class="tile relative block h-[108px] w-[108px]">
      <span
        class={["app-tile block h-full w-full", @dimmed && "brightness-[.62] grayscale"]}
        style={"background: #{@background}"}
      >
        <img
          :if={@logo}
          src={@logo}
          alt=""
          loading="lazy"
          referrerpolicy="no-referrer"
          class="h-full w-full object-contain p-[18px]"
        />
        <.artwork :if={!@logo} app={@app} name={@name} />
      </span>
      <span
        :if={@alert}
        class="absolute -right-2 -top-2 flex h-[30px] w-[30px] items-center justify-center rounded-full bg-warn shadow-lg"
      >
        <svg
          aria-hidden="true"
          class="h-4 w-4 stroke-backdrop"
          viewBox="0 0 16 16"
          stroke-width="3"
          stroke-linecap="round"
        >
          <path d="M8 2.5v6.5M8 13.2v.1" />
        </svg>
      </span>
    </span>
    """
  end

  @doc """
  The well-known app an image belongs to, or `nil`.
  """
  @spec identify(String.t()) :: atom() | nil
  def identify(image) do
    # Leave out the registry, tag and digest
    path = image |> String.split("@") |> hd() |> String.replace(~r/:[^\/:]*$/, "")
    parts = String.split(path, "/")

    Enum.find_value(@apps, fn {part, app} -> if part in parts, do: app end)
  end

  defp artwork(%{app: :jellyfin} = assigns) do
    ~H"""
    <svg aria-hidden="true" viewBox="0 0 108 108" class="block h-full w-full">
      <rect x="22" y="27" width="64" height="44" rx="9" fill="#ffffff" />
      <rect x="27" y="32" width="54" height="34" rx="5" fill="#2b1a78" />
      <path
        d="M48 40.500l15 8.500-15 8.500z"
        fill="#ffffff"
        stroke="#ffffff"
        stroke-width="3"
        stroke-linejoin="round"
      />
      <rect x="38" y="77" width="32" height="6" rx="3" fill="#d9ccff" />
    </svg>
    """
  end

  defp artwork(%{app: :home_assistant} = assigns) do
    ~H"""
    <svg aria-hidden="true" viewBox="0 0 108 108" class="block h-full w-full">
      <path
        d="M54 24L84 50v30a6 6 0 0 1-6 6H30a6 6 0 0 1-6-6V50z"
        fill="#ffffff"
        stroke="#ffffff"
        stroke-width="6"
        stroke-linejoin="round"
      />
      <path d="M54 21L86 49H22z" fill="#c9ebff" />
      <rect x="33" y="55" width="16" height="16" rx="3" fill="#ffbf47" />
      <path d="M58 89V62a4 4 0 0 1 4-4h9a4 4 0 0 1 4 4v27z" fill="#0d5fa8" />
    </svg>
    """
  end

  defp artwork(%{app: :immich} = assigns) do
    ~H"""
    <svg aria-hidden="true" viewBox="0 0 108 108" class="block h-full w-full">
      <rect x="30" y="22" width="56" height="56" rx="9" fill="#ff8a6b" transform="rotate(9 58 50)" />
      <rect x="22" y="28" width="60" height="58" rx="9" fill="#ffffff" />
      <rect x="26" y="32" width="52" height="50" rx="6" fill="#8fd3ff" />
      <circle cx="65" cy="45" r="6.500" fill="#ffcf4a" />
      <path d="M26 69l14-16 13 14 7-7 18 17a6 6 0 0 1-6 5H32a6 6 0 0 1-6-6z" fill="#1f8a70" />
      <path d="M26 76l14-10 12 9 8-5 17 9a6 6 0 0 1-5 3H32a6 6 0 0 1-6-6z" fill="#0f5e55" />
    </svg>
    """
  end

  defp artwork(%{app: :pihole} = assigns) do
    ~H"""
    <svg aria-hidden="true" viewBox="0 0 108 108" class="block h-full w-full">
      <path d="M54 21l28 10v22c0 17-11 28-28 35-17-7-28-18-28-35V31z" fill="#ffffff" />
      <path d="M54 21l28 10v22c0 17-11 28-28 35z" fill="#ffd3cd" />
      <path d="M43 43l22 22M65 43L43 65" stroke="#c41f36" stroke-width="8" stroke-linecap="round" />
    </svg>
    """
  end

  defp artwork(%{app: :vaultwarden} = assigns) do
    ~H"""
    <svg aria-hidden="true" viewBox="0 0 108 108" class="block h-full w-full">
      <rect x="28" y="80" width="12" height="9" rx="3" fill="#a9b8d0" />
      <rect x="68" y="80" width="12" height="9" rx="3" fill="#a9b8d0" />
      <rect x="21" y="22" width="66" height="62" rx="11" fill="#e9eff8" />
      <rect x="28" y="29" width="52" height="48" rx="6" fill="#b9c7dc" />
      <circle cx="54" cy="53" r="17" fill="#ffffff" />
      <path
        d="M54 41v24M43.600 47l20.800 12M64.400 47L43.600 59"
        stroke="#2f4469"
        stroke-width="4.500"
        stroke-linecap="round"
      />
      <circle cx="54" cy="53" r="5.500" fill="#ffbf47" />
    </svg>
    """
  end

  defp artwork(%{app: :uptime_kuma} = assigns) do
    ~H"""
    <svg aria-hidden="true" viewBox="0 0 108 108" class="block h-full w-full">
      <circle cx="54" cy="54" r="34" fill="#ffffff" />
      <path
        d="M27 56h13l7-17 12 32 7-15h15"
        fill="none"
        stroke="#08805c"
        stroke-width="6.500"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
    """
  end

  defp artwork(%{app: :gitea} = assigns) do
    ~H"""
    <svg aria-hidden="true" viewBox="0 0 108 108" class="block h-full w-full">
      <path
        d="M39 34v40M71 42c0 18-32 10-32 28"
        fill="none"
        stroke="#ffffff"
        stroke-width="7"
        stroke-linecap="round"
      />
      <circle cx="39" cy="32" r="10.500" fill="#ffffff" />
      <circle cx="39" cy="77" r="10.500" fill="#ffffff" />
      <circle cx="71" cy="38" r="10.500" fill="#ffffff" />
      <circle cx="39" cy="32" r="4.500" fill="#c9540f" />
      <circle cx="39" cy="77" r="4.500" fill="#c9540f" />
      <circle cx="71" cy="38" r="4.500" fill="#c9540f" />
    </svg>
    """
  end

  defp artwork(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class="flex h-full w-full items-center justify-center text-[52px] font-medium leading-none text-white"
    >
      {@name |> String.first() |> String.upcase()}
    </span>
    """
  end

  defp background(:jellyfin, _name), do: "linear-gradient(160deg, #9a6bff, #4b2fc0)"
  defp background(:home_assistant, _name), do: "linear-gradient(160deg, #4cc3f7, #0b6fc2)"
  defp background(:immich, _name), do: "linear-gradient(160deg, #ffffff, #dfe6f0)"
  defp background(:pihole, _name), do: "linear-gradient(160deg, #ff6b5e, #a8122b)"
  defp background(:vaultwarden, _name), do: "linear-gradient(160deg, #42597e, #14213d)"
  defp background(:uptime_kuma, _name), do: "linear-gradient(160deg, #4fdc9a, #08805c)"
  defp background(:gitea, _name), do: "linear-gradient(160deg, #ffc56b, #d8641a)"

  defp background(nil, name),
    do: Enum.at(@gradients, :erlang.phash2(name, length(@gradients)))
end
