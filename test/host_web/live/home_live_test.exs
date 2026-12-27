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
    {:ok, view, _html} = live(conn, ~p"/manage")
    assert has_element?(view, ~s(nav a[aria-current="page"]), "Manage")

    assert has_element?(view, "h1", "Manage")
    assert view |> element("button", "Not running") |> render_click() =~ "Not running"

    assert {:ok, _view, _html} = live(conn, ~p"/manage/unknown")
  end

  describe "editing" do
    defp widgets(view, area) do
      view
      |> element("#area-#{area}")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[data-widget]")
      |> LazyHTML.attribute("data-widget")
    end

    test "moves, removes and adds widgets on every open page", %{conn: conn} do
      {:ok, other, _html} = live(conn, ~p"/")
      {:ok, view, _html} = live(conn, ~p"/")
      refute has_element?(view, ~s([aria-label="Remove Clock"]))
      view |> element("button", "Edit") |> render_click()

      # What the script sends after dragging
      view |> element("#area-main") |> render_hook("move", %{id: "cpu", area: "main", index: 0})
      assert widgets(view, "main") == ["cpu", "clock", "apps"]
      assert has_element?(view, "[role=status]", "CPU moved")

      view |> element(~s([aria-label="Move CPU down"])) |> render_click()
      assert_push_event(view, "focus-widget", %{id: "cpu", direction: :down})
      assert widgets(view, "main") == ["clock", "cpu", "apps"]

      view |> element(~s([aria-label="Remove Storage"])) |> render_click()
      assert widgets(view, "side") == ["memory", "attention"]
      assert widgets(other, "main") == ["clock", "cpu", "apps"]
      assert widgets(other, "side") == ["memory", "attention"]

      view |> element(~s([aria-label="Add Storage"])) |> render_click()
      assert widgets(view, "side") == ["memory", "attention", "storage"]

      view |> element("button", "Reset") |> render_click()
      assert widgets(view, "main") == ["clock", "apps"]

      view |> element("button", "Done") |> render_click()
      refute has_element?(view, ~s([aria-label="Remove Clock"]))
    end

    test "can remove everything", %{conn: conn} do
      for id <- ~w(clock apps storage cpu memory attention), do: Host.Home.remove(id)
      {:ok, view, html} = live(conn, ~p"/")
      assert html =~ "There are no widgets here"
      refute has_element?(view, "[data-area]")

      view |> element("button", "Edit") |> render_click()
      assert has_element?(view, "#area-side")
      view |> element(~s([aria-label="Add Apps"])) |> render_click()
      view |> element("button", "Done") |> render_click()
      assert widgets(view, "main") == ["apps"]
    end

    test "keeps widgets in place while they may be dragged", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("button", "Edit") |> render_click()
      before = render(view)

      send(view.pid, :refresh)
      send(view.pid, :containers_refresh)
      send(view.pid, {:container_status_update, {"abc", :running}})
      assert render(view) == before
    end
  end
end
