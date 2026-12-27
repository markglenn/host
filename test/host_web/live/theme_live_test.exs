defmodule HostWeb.ThemeLiveTest do
  use HostWeb.ConnCase

  import Phoenix.LiveViewTest

  test "changes the theme of every open page", %{conn: conn} do
    {:ok, home, html} = live(conn, ~p"/")
    assert html =~ "--backdrop: 10 20 32;"

    {:ok, view, _html} = live(conn, ~p"/themes")
    assert has_element?(view, ~s(#theme-dusk[aria-pressed="true"]), "In use")

    view |> element("#theme-daylight") |> render_click()

    assert_push_event(home, "theme", %{css: ":root { color-scheme: light;" <> _})
    assert_push_event(view, "theme", %{css: _})
    assert has_element?(view, ~s(#theme-daylight[aria-pressed="true"]), "In use")
    assert has_element?(view, ~s(#theme-dusk[aria-pressed="false"]))

    # And of those that are opened later
    html = conn |> get(~p"/store") |> html_response(200)
    assert html =~ ":root { color-scheme: light;"
    assert html =~ "url(/themes/daylight/wallpaper.jpg)"
  end

  test "serves the wallpapers", %{conn: conn} do
    for theme <- Host.Themes.list(), name <- [theme.wallpaper, theme.wallpaper_blur] do
      conn = get(conn, "/themes/#{theme.id}/#{name}")
      assert response(conn, 200)
      assert response_content_type(conn, :jpg)
    end
  end
end
