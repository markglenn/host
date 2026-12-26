defmodule HostWeb.HomeLiveTest do
  use HostWeb.ConnCase

  import Phoenix.LiveViewTest

  # These also pass without Docker, the pages then say it can't be reached

  test "shows the home page", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/")

    assert html =~ "Needs attention"
    assert has_element?(view, ~s(nav a[aria-current="page"]), "Home")
  end

  test "shows the apps, also with an unknown container in the URL", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/containers")
    assert has_element?(view, ~s(nav a[aria-current="page"]), "Manage")

    assert view |> element("button", "Not running") |> render_click() =~ "Apps"

    assert {:ok, _view, _html} = live(conn, ~p"/containers/unknown")
  end
end
