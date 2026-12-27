defmodule HostWeb.Theme do
  @moduledoc """
  Puts the theme on a page, as CSS variables.

  The classes in `assets/tailwind.config.js` and `assets/css/app.css` use them. As a
  plug this sets them when a page is loaded, and as a LiveView hook when another
  theme is chosen while a page is open.
  """
  @behaviour Plug

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView

  alias Host.Themes
  alias Host.Themes.Theme

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts), do: Plug.Conn.assign(conn, :theme_css, css(Themes.current()))

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket), do: Themes.subscribe()

    {:cont,
     socket
     |> assign(:theme, Themes.current())
     |> attach_hook(:theme, :handle_info, &handle_info/2)}
  end

  defp handle_info({:theme_changed, theme}, socket) do
    {:halt, socket |> assign(:theme, theme) |> push_event("theme", %{css: css(theme)})}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  @spec css(Theme.t()) :: String.t()
  def css(theme), do: ":root { color-scheme: #{theme.mode}; #{variables(theme)} }"

  @doc """
  The variables of a theme, which can also be the style of a single element.
  """
  @spec variables(Theme.t()) :: String.t()
  def variables(theme) do
    colors =
      for {name, {red, green, blue}} <- theme.colors,
          do: {String.replace(name, "_", "-"), "#{red} #{green} #{blue}"}

    others = [
      {"corner", theme.corners},
      # A dark terminal is hard to read when a light page shines through it
      {"terminal-alpha", if(theme.mode == :dark, do: "0.66", else: "1")},
      {"wallpaper", image(theme, theme.wallpaper)},
      {"wallpaper-blur", image(theme, theme.wallpaper_blur)}
    ]

    Enum.map_join(colors ++ others, " ", fn {name, value} -> "--#{name}: #{value};" end)
  end

  defp image(theme, name), do: "url(/themes/#{theme.id}/#{name})"
end
