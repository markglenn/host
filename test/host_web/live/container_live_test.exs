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
      {:ok, view, _html} = live(conn, ~p"/manage")

      assert view |> element("#container-abc") |> render() =~ "nginx:latest"
      assert view |> element("#container-abc") |> render() =~ "8080"
      assert has_element?(view, "#container-def", "database")
    end

    test "filters containers", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")

      view |> element("button", "Not running") |> render_click()

      refute has_element?(view, "#container-abc")
      assert has_element?(view, "#container-def")
    end

    test "stops and starts containers", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")

      view |> element("#container-abc button", "Stop") |> render_click()
      assert_receive {:docker, "POST", "/containers/abc/stop" <> _}, 2_000

      view |> element("#container-def button", "Start") |> render_click()
      assert_receive {:docker, "POST", "/containers/def/start"}, 2_000
    end

    test "updates the status", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")

      send(view.pid, {:container_status_update, {"abc", :exited}})

      assert has_element?(view, "#container-abc button", "Start")
    end
  end

  describe "Change port" do
    setup do
      dir = Application.fetch_env!(:host, Host.Apps)[:data_dir]
      File.rm_rf!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir}
    end

    defp start_project(labels) do
      container = listed_container(%{"Labels" => labels})

      FakeDocker.start(fn
        "GET", "/containers/json" <> _ -> {200, [container]}
        _, _ -> {404, %{"message" => "Not found"}}
      end)
    end

    defp put_app(dir, id, manifest) do
      File.mkdir_p!(Path.join(dir, id))

      manifest =
        Map.merge(%{id: id, name: "Shop", version: "1", tagline: "Sells", port: 8080}, manifest)

      File.write!(Path.join([dir, id, "app.yml"]), Jason.encode!(manifest))

      File.write!(Path.join([dir, id, "docker-compose.yml"]), """
      services: {web: {image: shop, ports: ["8080:80"]}, db: {image: postgres}}
      """)
    end

    test "leads to where an app has its port", %{conn: conn, dir: dir} do
      put_app(dir, "shop", %{})

      start_project(%{
        "com.docker.compose.project" => "host-shop",
        "com.docker.compose.service" => "web"
      })

      {:ok, view, _html} = live(conn, ~p"/manage")
      assert has_element?(view, ~s(a[href="/store/shop#port"]), "Change port")

      put_app(dir, "shop", %{source: "compose"})
      {:ok, view, _html} = live(conn, ~p"/manage")
      assert has_element?(view, ~s(a[href="/store/shop/edit"]), "Change port")

      adopted = %{project: "host-shop", dir: "/srv", files: ["/srv/compose.yml"], env_files: []}
      put_app(dir, "shop", %{source: "adopted", adopted: adopted})
      {:ok, view, _html} = live(conn, ~p"/manage")
      assert has_element?(view, ~s(a[href="/store/shop/files"]), "Change port")
    end

    test "has none for a part of an app without a port", %{conn: conn, dir: dir} do
      put_app(dir, "shop", %{})

      start_project(%{
        "com.docker.compose.project" => "host-shop",
        "com.docker.compose.service" => "db"
      })

      {:ok, view, _html} = live(conn, ~p"/manage")
      refute has_element?(view, "a", "Change port")
    end

    test "says what to do for other containers", %{conn: conn} do
      start_project(%{"com.docker.compose.project" => "theirs"})
      {:ok, view, _html} = live(conn, ~p"/manage")
      refute has_element?(view, "a", "Change port")
      view |> element("button", "Details") |> render_click()
      assert has_element?(view, ~s(a[href="/store/adopt"]), "adopt this app")
    end

    test "explains why a container without Compose has none", %{conn: conn} do
      start_project(%{})
      {:ok, view, _html} = live(conn, ~p"/manage")
      refute has_element?(view, "a", "Change port")
      view |> element("button", "Details") |> render_click()
      assert has_element?(view, "dd", "Docker can't change the ports")
    end
  end

  describe "Show" do
    setup [:start_docker]

    test "displays the selected container", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")
      view |> element("#container-abc a") |> render_click()

      assert_patch(view, ~p"/manage/abc")
      assert has_element?(view, "h2", "web")
      assert has_element?(view, ~s([data-type="logs"][data-container-id="abc"]))

      view |> element("button", "Details") |> render_click()
      assert has_element?(view, "dd", "8080 → 80/tcp")
    end

    test "only has a terminal for containers that are running", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage/abc")
      assert has_element?(view, ~s(a[href="/manage/abc/shell"]))

      {:ok, view, _html} = live(conn, ~p"/manage/def")
      assert has_element?(view, "h2", "database")
      refute has_element?(view, ~s(a[href="/manage/def/shell"]))
    end

    test "opens the terminal and logs in their own window", %{conn: conn} do
      for type <- ["shell", "logs"] do
        {:ok, view, _html} = live(conn, "/manage/abc/#{type}")
        assert has_element?(view, ~s([data-type="#{type}"][data-container-id="abc"]))
      end
    end
  end

  test "says when Docker can't be reached", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/manage")
    assert has_element?(view, ~s([role="alert"]), "reach Docker")
  end
end
