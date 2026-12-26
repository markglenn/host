defmodule HostWeb.StoreLiveTest do
  use HostWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Host.Apps

  setup do
    data_dir = Application.fetch_env!(:host, Apps)[:data_dir]
    File.rm_rf!(data_dir)
    on_exit(fn -> File.rm_rf!(data_dir) end)

    Apps.subscribe()
  end

  test "installs and uninstalls an app", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store")
    view |> element("#app-working") |> render_click()
    assert_patch(view, ~p"/store/working")

    view |> element("button", "Install") |> render_click()
    assert_receive {:app_finished, "working", :install, :ok}, 5_000
    assert render(view) =~ "Sign in to The working app"

    view |> element("button", "Uninstall") |> render_click()
    view |> element("button", "Uninstall and keep data") |> render_click()
    assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000
    assert has_element?(view, "button", "Install")
    refute render(view) =~ "Sign in to"
  end

  test "shows why an install failed", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store/broken")
    view |> element("button", "Install") |> render_click()
    assert_receive {:app_finished, "broken", :install, {:error, _}}, 5_000
    assert render(view) =~ "pull access denied"
  end

  test "finds apps by category and by searching all of them", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store")
    assert has_element?(view, "#app-sonarr")
    refute has_element?(view, "#app-firefox")

    form = element(view, "#store-filter")
    render_change(form, %{search: "", category: "Desktop apps"})
    assert has_element?(view, "#app-firefox")
    refute has_element?(view, "#app-sonarr")

    render_change(form, %{search: "SONARR", category: "Desktop apps"})
    assert has_element?(view, "#app-sonarr")
    refute has_element?(view, "#app-firefox")
  end

  test "installs an app of LinuxServer.io", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store/sonarr")
    view |> element("button", "Install") |> render_click()
    assert_receive {:app_finished, "sonarr", :install, :ok}, 5_000
    assert has_element?(view, "button", "Uninstall")
    assert [%{id: "sonarr", source: :linuxserver}] = Apps.list_installed()
  end

  test "goes to the store for an unknown app", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/store"}}} = live(conn, ~p"/store/unknown")
  end
end
