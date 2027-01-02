defmodule HomeyardWeb.TerminalLiveTest do
  # Not async, as the Docker socket is replaced for the whole app
  use HomeyardWeb.ConnCase

  import Phoenix.LiveViewTest
  import Homeyard.ContainersFixtures

  alias Homeyard.FakeDocker
  alias Homeyard.Terminals

  setup do
    web = listed_container()

    others =
      for {id, name, state} <- [{"db", "database", "running"}, {"old", "stopped", "exited"}] do
        listed_container(%{
          "Id" => id,
          "Names" => ["/#{name}"],
          "State" => state,
          "Status" => "-",
          "Image" => "postgres:18",
          "Ports" => []
        })
      end

    FakeDocker.start(fn
      "GET", "/containers/json" <> _ -> {200, [web | others]}
      # Manage also asks how much they use
      "GET", _stats -> {404, %{"message" => "No such container"}}
    end)
  end

  # In place of a shell, as this Docker has none
  defp put_shell(id, container_id, tab, changes \\ %{}) do
    info =
      Map.merge(
        %{
          id: id,
          container_id: container_id,
          started_at: DateTime.utc_now(),
          viewers: 0,
          used: true,
          place: %{tab: tab, direction: :row}
        },
        changes
      )

    case Registry.register(Terminals.Registry, id, info) do
      {:ok, _} -> :ok
      {:error, _} -> Registry.update_value(Terminals.Registry, id, fn _ -> info end)
    end

    Terminals.broadcast_change()
  end

  defp end_shell(id) do
    Registry.unregister(Terminals.Registry, id)
    Terminals.broadcast_change()
  end

  defp pane(container_id, active \\ true),
    do: ~s([data-pane][data-container-id="#{container_id}"][data-active="#{active}"])

  defp topics(view) do
    Regex.scan(~r/data-topic="([^"]+)"/, render(view), capture: :all_but_first) |> List.flatten()
  end

  test "opens a terminal in a container that is running", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/terminal")
    assert has_element?(view, "#pick-abc", "web")
    refute has_element?(view, "#pick-old")

    view |> form("#terminal-search", search: "POST data") |> render_change()
    refute has_element?(view, "#pick-abc")

    view |> form("#terminal-search", search: "POST data") |> render_submit()
    assert has_element?(view, pane("db"))
  end

  test "a link opens a container once", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/terminal?container=abc")
    assert "/terminal?tab=" <> _ = assert_patch(view)
    assert has_element?(view, pane("abc"))

    put_shell("one", "db", "1")
    {:ok, view, _html} = live(conn, ~p"/terminal?container=db")
    assert_patch(view, ~p"/terminal?tab=1")
    assert topics(view) == ["one"]

    # Manage asks the window that is already open
    view |> element("#terminal-page") |> render_hook("pick", %{id: "abc"})
    assert has_element?(view, pane("abc"))
    assert has_element?(view, pane("db", false))
  end

  test "a link to a container that isn't running says so", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/terminal?container=old")
    assert_patch(view, ~p"/terminal")
    assert render(view) =~ "isn&#39;t running"
    refute has_element?(view, "[data-pane]")
  end

  test "shows the shells that are open, in their tabs", %{conn: conn} do
    put_shell("one", "abc", "1")
    put_shell("two", "db", "1")
    put_shell("three", "abc", "2")
    {:ok, view, _html} = live(conn, ~p"/terminal?tab=2")

    assert has_element?(view, "#tab-1", "web + database")
    assert has_element?(view, ~s(#tab-2 [aria-current="page"]), "web")
    assert has_element?(view, "#panes-1.invisible " <> pane("db", false))
    assert has_element?(view, "#panes-2 " <> pane("abc"))

    # Started on another device
    put_shell("four", "db", "3")
    assert has_element?(view, "#tab-3", "database")
    assert has_element?(view, ~s(#tab-2 [aria-current="page"]))
  end

  test "splits a tab and changes its direction", %{conn: conn} do
    put_shell("one", "abc", "1")
    {:ok, view, _html} = live(conn, ~p"/terminal")
    refute has_element?(view, "#terminal-arrange")

    view |> element("#terminal-split") |> render_click()
    assert ["one", new] = topics(view)
    assert has_element?(view, ~s(#panes-1 [data-topic="#{new}"][data-container-id="abc"]))
    assert has_element?(view, ~s([data-topic="#{new}"][data-tab="1"][data-direction="row"]))

    view |> element("#terminal-arrange", "Stack") |> render_click()
    assert_receive {:"$gen_cast", {:place, %{tab: "1", direction: :column}}}
    assert has_element?(view, ~s([data-topic="#{new}"][data-direction="column"]))

    # Another container next to them
    view |> element("#terminal-new") |> render_click()
    view |> element("#pick-db button", "Split") |> render_click()
    assert has_element?(view, "#panes-1 " <> pane("db"))

    view |> element("#terminal-split") |> render_click()
    assert has_element?(view, "#terminal-split[disabled]")
  end

  test "splits the terminal that was used last", %{conn: conn} do
    put_shell("one", "abc", "1")
    put_shell("two", "db", "1")
    {:ok, view, _html} = live(conn, ~p"/terminal")

    view |> element("#terminal-one") |> render_hook("focus-pane", %{id: "one"})
    view |> element("#terminal-split") |> render_click()

    assert view
           |> element("#panes-1")
           |> render()
           |> String.split(~s(data-container-id="abc"))
           |> length() == 3
  end

  test "ends the shells of a tab that is closed", %{conn: conn} do
    put_shell("one", "abc", "1")
    put_shell("two", "db", "2")
    {:ok, view, _html} = live(conn, ~p"/terminal?tab=2")

    view |> element(~s(#tab-2 button[phx-click="close-tab"])) |> render_click()
    assert_receive {:"$gen_cast", :stop}
    assert has_element?(view, ~s(#tab-1 [aria-current="page"]))
    refute has_element?(view, "#panes-2")

    # The window has nothing left to show
    view |> element(~s(#tab-1 button[phx-click="close-tab"])) |> render_click()
    assert_push_event(view, "close-window", %{})
  end

  test "a shell that ends goes away, unless it was never used", %{conn: conn} do
    put_shell("one", "abc", "1")
    put_shell("two", "db", "1", %{used: false})
    {:ok, view, _html} = live(conn, ~p"/terminal")

    end_shell("one")
    end_shell("two")
    refute has_element?(view, "#pane-one")
    assert has_element?(view, "#pane-two")

    view |> element("#terminal-two") |> render_hook("restart-pane", %{id: "two"})
    refute has_element?(view, "#pane-two")
    assert has_element?(view, "#panes-1 " <> pane("db"))
  end
end
