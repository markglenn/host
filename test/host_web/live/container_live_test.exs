defmodule HostWeb.ContainerLiveTest do
  # Not async, as the Docker socket is replaced for the whole app
  use HostWeb.ConnCase

  import Phoenix.LiveViewTest
  import Host.ContainersFixtures

  alias Host.FakeDocker

  defp start_docker(_) do
    web = listed_container()

    database =
      listed_container(%{
        "Id" => "def",
        "Names" => ["/database"],
        "State" => "exited",
        "Status" => "Exited (0) 2 hours ago",
        "Image" => "postgres:18",
        "Ports" => []
      })

    FakeDocker.start(fn
      "GET", "/containers/json" <> _ -> {200, [web, database]}
      "GET", "/containers/abc/json" -> {200, inspected_container()}
      "GET", "/containers/abc/stats" <> _ -> {404, %{"message" => "No stats"}}
      "POST", _ -> {204, nil}
    end)
  end

  describe "Index" do
    setup [:start_docker]

    test "lists all containers", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/containers")

      assert view |> element("#container-abc") |> render() =~ "nginx:latest"
      assert view |> element("#container-abc") |> render() =~ "8080"
      assert has_element?(view, "#container-def", "database")
    end

    test "filters containers", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/containers")

      view |> element("button", "Not running") |> render_click()

      refute has_element?(view, "#container-abc")
      assert has_element?(view, "#container-def")
    end

    test "stops and starts containers", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/containers")

      view |> element("#container-abc button", "Stop") |> render_click()
      assert_receive {:docker, "POST", "/containers/abc/stop" <> _}, 2_000

      view |> element("#container-def button", "Start") |> render_click()
      assert_receive {:docker, "POST", "/containers/def/start"}, 2_000
    end

    test "updates the status", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/containers")

      send(view.pid, {:container_status_update, {"abc", :exited}})

      assert has_element?(view, "#container-abc button", "Start")
    end
  end

  describe "Show" do
    setup [:start_docker]

    test "displays the selected container", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/containers")
      view |> element("#container-abc a") |> render_click()

      assert_patch(view, ~p"/containers/abc")
      assert has_element?(view, "h2", "web")
      assert has_element?(view, ~s([data-type="logs"][data-container-id="abc"]))

      view |> element("button", "Details") |> render_click()
      assert has_element?(view, "dd", "8080 → 80/tcp")
    end

    test "only has a terminal for containers that are running", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/containers/abc")
      assert has_element?(view, ~s(a[href="/containers/abc/shell"]))

      {:ok, view, _html} = live(conn, ~p"/containers/def")
      assert has_element?(view, "h2", "database")
      refute has_element?(view, ~s(a[href="/containers/def/shell"]))
    end

    test "opens the terminal and logs in their own window", %{conn: conn} do
      for type <- ["shell", "logs"] do
        {:ok, view, _html} = live(conn, "/containers/abc/#{type}")
        assert has_element?(view, ~s([data-type="#{type}"][data-container-id="abc"]))
      end
    end
  end

  test "says when Docker can't be reached", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/containers")
    assert has_element?(view, ~s([role="alert"]), "reach Docker")
  end
end
