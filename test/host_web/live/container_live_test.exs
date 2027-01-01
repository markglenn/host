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

  describe "Compose projects" do
    setup do
      dir = Application.fetch_env!(:host, Host.Apps)[:data_dir]
      File.rm_rf!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      container = fn id, name, project, service, more ->
        labels = %{
          "com.docker.compose.project" => project,
          "com.docker.compose.service" => service
        }

        %{"Id" => id, "Names" => ["/" <> name], "Labels" => labels}
        |> Map.merge(more)
        |> listed_container()
      end

      failed = %{"State" => "exited", "Status" => "Exited (1) 2 hours ago", "Ports" => []}

      containers = [
        container.("web", "shop-web-1", "shop", "web", %{}),
        container.("db", "a-database", "shop", "db", failed),
        container.("blog", "blog-app-1", "blog", "app", %{}),
        listed_container(%{"Id" => "alone", "Names" => ["/alone"], "Labels" => %{}})
      ]

      FakeDocker.start(fn
        "GET", "/containers/json" <> _ -> {200, containers}
        _, _ -> {404, %{"message" => "Not found"}}
      end)

      %{dir: dir}
    end

    defp row_ids(view) do
      ~r/<tr[^>]* id="([^"]+)"/
      |> Regex.scan(view |> element("#containers") |> render(), capture: :all_but_first)
      |> List.flatten()
    end

    test "are grouped when they have more than one container", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")

      assert row_ids(view) ==
               ~w(container-alone container-blog project-shop container-db container-web)

      assert has_element?(view, "#project-shop", "1 of 2 running")
      assert has_element?(view, "#project-shop", "1 needs attention")
      assert view |> element("#container-db th") |> render() =~ ~r/>\s*db\s*</
      assert has_element?(view, "#container-blog", "blog-app-1")
      # The first row is the one that is selected
      assert has_element?(view, "h2", "alone")
    end

    test "can be collapsed", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")

      view |> element("#project-shop button") |> render_click()
      assert has_element?(view, ~s(#project-shop [aria-expanded="false"]), "1 needs attention")
      assert row_ids(view) == ~w(container-alone container-blog project-shop)

      view |> element("#project-shop button") |> render_click()
      assert has_element?(view, "#container-web")
    end

    test "stay together when they are filtered", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")

      view |> element("button", "Not running") |> render_click()
      assert row_ids(view) == ~w(project-shop container-db)
      assert has_element?(view, "#project-shop", "1 of 2 running")
    end

    test "have the name of the app that Host manages", %{conn: conn, dir: dir} do
      adopted = %{project: "shop", dir: "/srv", files: ["/srv/compose.yml"], env_files: []}
      put_app(dir, "my-shop", %{name: "My Shop", source: "adopted", adopted: adopted})

      {:ok, view, _html} = live(conn, ~p"/manage")
      assert has_element?(view, "#project-shop button", "My Shop")
    end
  end

  describe "Configure" do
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
    end

    test "leads to the settings of an app", %{conn: conn, dir: dir} do
      put_app(dir, "shop", %{})

      start_project(%{
        "com.docker.compose.project" => "host-shop",
        "com.docker.compose.service" => "web"
      })

      {:ok, view, _html} = live(conn, ~p"/manage")
      assert has_element?(view, ~s(a[href="/store/shop"]), "Configure")

      put_app(dir, "shop", %{source: "compose"})
      {:ok, view, _html} = live(conn, ~p"/manage")
      assert has_element?(view, ~s(a[href="/store/shop/edit"]), "Configure")

      adopted = %{project: "host-shop", dir: "/srv", files: ["/srv/compose.yml"], env_files: []}
      put_app(dir, "shop", %{source: "adopted", adopted: adopted})
      {:ok, view, _html} = live(conn, ~p"/manage")
      assert has_element?(view, ~s(a[href="/store/shop/files"]), "Configure")
    end

    test "is also there for a part of an app, such as its database", %{conn: conn, dir: dir} do
      put_app(dir, "shop", %{})

      start_project(%{
        "com.docker.compose.project" => "host-shop",
        "com.docker.compose.service" => "db"
      })

      {:ok, view, _html} = live(conn, ~p"/manage")
      assert has_element?(view, ~s(a[href="/store/shop"]), "Configure")
    end

    test "says what to do for other containers", %{conn: conn} do
      start_project(%{"com.docker.compose.project" => "theirs"})
      {:ok, view, _html} = live(conn, ~p"/manage")
      refute has_element?(view, "a", "Configure")
      view |> element("button", "Details") |> render_click()
      assert has_element?(view, ~s(a[href="/store/adopt"]), "adopt this app")
    end

    test "explains why a container without Compose has none", %{conn: conn} do
      start_project(%{})
      {:ok, view, _html} = live(conn, ~p"/manage")
      refute has_element?(view, "a", "Configure")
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

    test "keeps the shell in the address of its page", %{conn: conn} do
      assert {:error, {_, %{to: "/manage/abc/shell?session=" <> session = path}}} =
               live(conn, ~p"/manage/abc/shell")

      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, ~s([data-type="shell"][data-topic="#{session}"]))
    end

    test "lists the open terminals", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")
      refute has_element?(view, "#terminals")

      # In place of a shell, as this Docker has none
      info = %{id: "one", container_id: "abc", started_at: DateTime.utc_now(), viewers: 0}
      {:ok, _} = Registry.register(Host.Terminals.Registry, "one", info)
      Host.Terminals.broadcast_change()

      assert has_element?(view, "#terminal-one", "web")
      assert has_element?(view, "#terminal-one", "not open anywhere")
      assert has_element?(view, ~s(#terminal-one a[href="/manage/abc/shell?session=one"]))

      view |> element("#terminal-one button", "End") |> render_click()
      assert_receive {:"$gen_cast", :stop}
    end

    test "opens the terminal and logs in their own window", %{conn: conn} do
      for type <- ["shell", "logs"] do
        {:ok, view, _html} = live(conn, "/manage/abc/#{type}?session=one")
        assert has_element?(view, ~s([data-type="#{type}"][data-container-id="abc"]))
      end
    end
  end

  test "says when Docker can't be reached", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/manage")
    assert has_element?(view, ~s([role="alert"]), "reach Docker")
  end
end
