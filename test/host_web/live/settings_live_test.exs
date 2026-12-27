defmodule HostWeb.SettingsLiveTest do
  use HostWeb.ConnCase

  import Phoenix.LiveViewTest

  test "changes the theme of every open page", %{conn: conn} do
    {:ok, home, html} = live(conn, ~p"/")
    assert html =~ "--backdrop: 10 20 32;"

    {:ok, view, _html} = live(conn, ~p"/settings")
    assert has_element?(view, ~s(nav a[aria-current="page"]), "Settings")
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

  test "has a section for everything in the side bar", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings")

    for section <- ["Clock", "Folders", "App access", "About", "Theme"] do
      view |> element("main nav a", section) |> render_click()
      assert has_element?(view, ~s(main nav a[aria-current="page"]), section)
      assert has_element?(view, "main h2", section)
    end

    assert {:error, {:live_redirect, %{to: "/settings"}}} = live(conn, ~p"/settings/unknown")
  end

  test "changes the clock", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings/clock")
    assert has_element?(view, ~s(button[aria-pressed="true"]), "Automatic")
    view |> element("button", "24 hours") |> render_click()
    assert has_element?(view, ~s(button[aria-pressed="true"]), "24 hours")

    {:ok, home, _html} = live(conn, ~p"/")
    assert has_element?(home, ~s(#clock[data-format="24"]))
  end

  test "adds and removes a place for folders", %{conn: conn} do
    path = Path.expand("tmp/test_settings")
    File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf!(path) end)

    {:ok, view, _html} = live(conn, ~p"/settings/folders")
    view |> element("form") |> render_submit(%{path: "/etc"})
    assert has_element?(view, "main [role=alert]", "system")

    view |> element("form") |> render_submit(%{path: path})
    refute has_element?(view, "main [role=alert]")
    assert has_element?(view, "#places", path)

    view |> element("#places button", "Remove") |> render_click()
    refute has_element?(view, "#places", path)
  end

  test "changes who can open apps", %{conn: conn} do
    data_dir = Application.fetch_env!(:host, Host.Apps)[:data_dir]
    File.rm_rf!(data_dir)
    on_exit(fn -> File.rm_rf!(data_dir) end)
    Host.Apps.subscribe()
    :ok = Host.Apps.install("working")
    assert_receive {:app_finished, "working", :install, :ok}, 5_000

    {:ok, view, _html} = live(conn, ~p"/settings/apps")
    refute has_element?(view, "#other-access")
    view |> element("button", "Every device") |> render_click()
    assert has_element?(view, "#other-access")

    view |> element("#other-access button") |> render_click()
    assert_receive {:app_finished, "working", :access, :ok}, 5_000
    refute has_element?(view, "#other-access")
  end

  test "shows the version of Docker", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/settings/about")
    assert html =~ "Can&#39;t be reached"

    Host.FakeDocker.start(fn "GET", _path -> {200, %{"Version" => "29.10.2"}} end)
    {:ok, _view, html} = live(conn, ~p"/settings/about")
    assert html =~ "29.10.2"
  end
end
