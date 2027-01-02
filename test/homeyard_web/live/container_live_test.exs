defmodule HomeyardWeb.ContainerLiveTest do
  # Not async, as the Docker socket is replaced for the whole app
  use HomeyardWeb.ConnCase

  import Phoenix.LiveViewTest
  import Homeyard.ContainersFixtures

  alias Homeyard.FakeDocker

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
  end

  test "updates the status", %{conn: conn} do
    requests = :counters.new(1, [])

    # Only answers while the page is opened. The refresh in the background would say that
    # the container still runs.
    FakeDocker.start(fn
      "GET", "/containers/json" <> _ ->
        :counters.add(requests, 1, 1)
        if :counters.get(requests, 1) > 2, do: Process.sleep(:infinity)
        {200, [listed_container()]}

      _, _ ->
        {404, %{"message" => "Not found"}}
    end)

    {:ok, view, _html} = live(conn, ~p"/manage")
    send(view.pid, {:container_status_update, {"abc", :exited}})
    assert has_element?(view, "#container-abc button", "Start")
  end

  describe "Compose projects" do
    setup do
      dir = Application.fetch_env!(:homeyard, Homeyard.Apps)[:data_dir]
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

      {:ok, docker} = Agent.start_link(fn -> containers end)

      FakeDocker.start(fn
        "GET", "/containers/json" <> _ -> {200, Agent.get(docker, & &1)}
        _, _ -> {404, %{"message" => "Not found"}}
      end)

      %{dir: dir, docker: docker}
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
      refute has_element?(view, "#selected")
    end

    test "can be switched between", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage/web")
      assert has_element?(view, ~s(#siblings a[aria-current="page"]), "web")
      view |> element("#siblings a", "db") |> render_click()
      assert_patch(view, ~p"/manage/db")
      assert has_element?(view, "h1", "a-database")
      assert has_element?(view, "#selected button", "Start")
    end

    test "can be collapsed", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")

      view |> element("#project-shop button[aria-expanded]") |> render_click()
      assert has_element?(view, ~s(#project-shop [aria-expanded="false"]), "1 needs attention")
      assert row_ids(view) == ~w(container-alone container-blog project-shop)

      view |> element("#project-shop button[aria-expanded]") |> render_click()
      assert has_element?(view, "#container-web")
    end

    test "stay together when they are filtered", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")

      view |> element("button", "Not running") |> render_click()
      assert row_ids(view) == ~w(project-shop container-db)
      assert has_element?(view, "#project-shop", "1 of 2 running")
    end

    test "have the name of the app that Homeyard manages", %{conn: conn, dir: dir} do
      adopted = %{project: "shop", dir: "/srv", files: ["/srv/compose.yml"], env_files: []}
      put_app(dir, "my-shop", %{name: "My Shop", source: "adopted", adopted: adopted})

      {:ok, view, _html} = live(conn, ~p"/manage")
      assert has_element?(view, "#project-shop button", "My Shop")
    end

    # A Compose that waits for a file, and fails when that has text
    defp start_compose(dir) do
      File.mkdir_p!(dir)
      script = Path.join(dir, "compose.sh")

      File.write!(script, """
      #!/bin/sh
      echo "$PWD $*" >> #{dir}/calls
      while [ ! -e #{dir}/done ]; do sleep 0.02; done
      cat #{dir}/done
      [ ! -s #{dir}/done ]
      """)

      File.chmod!(script, 0o755)
      config = Application.fetch_env!(:homeyard, Homeyard.Apps)
      Application.put_env(:homeyard, Homeyard.Apps, Keyword.put(config, :compose, [script]))
      on_exit(fn -> Application.put_env(:homeyard, Homeyard.Apps, config) end)
      Homeyard.Apps.subscribe()
    end

    test "are stopped as a whole", %{conn: conn, dir: dir} do
      start_compose(dir)
      {:ok, view, _html} = live(conn, ~p"/manage")
      refute has_element?(view, "#project-shop button", "Start")

      view |> element("#project-shop button", "Stop") |> render_click()
      assert_receive {:app_progress, "project:shop", _}
      assert has_element?(view, "#project-shop button[disabled]", "Stopping…")

      # Another page also shows it
      {:ok, other, _html} = live(conn, ~p"/manage")
      assert has_element?(other, "#project-shop button[disabled]", "Stopping…")

      File.write!(Path.join(dir, "done"), "")
      assert_finished({:app_finished, "project:shop", :stop, :ok})
      assert has_element?(view, "#project-shop button:not([disabled])", "Stop")
      refute has_element?(view, "#project-shop [role=alert]")

      assert File.read!(Path.join(dir, "calls")) ==
               "/ --progress json --project-name shop stop\n"
    end

    test "say why they can't be started", %{conn: conn, dir: dir, docker: docker} do
      start_compose(dir)
      adopted = %{project: "shop", dir: "/srv", files: ["/srv/compose.yml"], env_files: []}
      put_app(dir, "my-shop", %{name: "My Shop", source: "adopted", adopted: adopted})
      {:ok, view, _html} = live(conn, ~p"/manage")

      # A refresh in the background has to find the same
      Agent.update(docker, fn containers ->
        for container <- containers, do: %{container | "State" => "exited"}
      end)

      for id <- ["web", "db"], do: send(view.pid, {:container_status_update, {id, :exited}})
      File.write!(Path.join(dir, "done"), "the database is unhealthy\n")
      view |> element("#project-shop button", "Start") |> render_click()
      assert_finished({:app_finished, "my-shop", :start, {:error, _}})
      assert has_element?(view, "#project-shop [role=alert]", "the database is unhealthy")
    end

    test "can't be changed while something else is done with them", %{conn: conn, dir: dir} do
      start_compose(dir)
      {:ok, view, _html} = live(conn, ~p"/manage")
      :ok = Homeyard.Apps.change_project(:stop, "shop")
      assert {:error, "Something" <> _} = Homeyard.Apps.change_project(:start, "shop")
      assert_receive {:app_progress, "project:shop", _}
      assert has_element?(view, "#project-shop button[disabled]")
      File.write!(Path.join(dir, "done"), "")
      assert_finished({:app_finished, "project:shop", :stop, :ok})
    end
  end

  describe "Configure" do
    setup do
      dir = Application.fetch_env!(:homeyard, Homeyard.Apps)[:data_dir]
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
        "com.docker.compose.project" => "homeyard-shop",
        "com.docker.compose.service" => "web"
      })

      {:ok, view, _html} = live(conn, ~p"/manage/abc")
      view |> element("button", "Configure") |> render_click()
      assert has_element?(view, "#configure #port-input")

      put_app(dir, "shop", %{source: "compose"})
      {:ok, view, _html} = live(conn, ~p"/manage/abc")
      view |> element("button", "Configure") |> render_click()
      assert has_element?(view, ~s(#configure a[href="/store/shop/edit"]))

      adopted = %{
        project: "homeyard-shop",
        dir: "/srv",
        files: ["/srv/compose.yml"],
        env_files: []
      }

      put_app(dir, "shop", %{source: "adopted", adopted: adopted})
      {:ok, view, _html} = live(conn, ~p"/manage/abc")
      view |> element("button", "Configure") |> render_click()
      assert has_element?(view, ~s(#configure a[href="/store/shop/files"]))
    end

    test "opens an app to other devices", %{conn: conn, dir: dir} do
      Homeyard.Apps.subscribe()
      :ok = Homeyard.Apps.install("working")
      assert_finished({:app_finished, "working", :install, :ok})
      compose = Path.join(dir, "working/docker-compose.yml")
      env = Path.join(dir, "working/.env")

      labels = %{
        "com.docker.compose.project" => "homeyard-working",
        "com.docker.compose.service" => "server"
      }

      {:ok, address} = Agent.start_link(fn -> "127.0.0.1" end)

      FakeDocker.start(fn
        "GET", "/containers/json" <> _ ->
          port = %{
            "IP" => Agent.get(address, & &1),
            "PrivatePort" => 80,
            "PublicPort" => 8080,
            "Type" => "tcp"
          }

          {200, [listed_container(%{"Labels" => labels, "Ports" => [port]})]}

        _, _ ->
          {404, %{"message" => "Not found"}}
      end)

      # Its file has an address of its own, so another one would change nothing
      File.write!(compose, ~s(services: {server: {image: working, ports: ["127.0.0.1:8080:80"]}}))
      {:ok, view, _html} = live(conn, ~p"/manage/working")
      assert has_element?(view, "#access", "Compose file")
      refute has_element?(view, "#access button")

      File.write!(
        compose,
        ~s(services: {server: {image: working, ports: ["${APP_BIND}:${APP_PORT}:80"]}})
      )

      {:ok, view, _html} = live(conn, ~p"/manage/working")
      Agent.update(address, fn _ -> "0.0.0.0" end)
      view |> element("#access button", "Allow my network") |> render_click()
      assert_finished({:app_finished, "working", :access, :ok})

      assert File.read!(env) =~ "APP_BIND=0.0.0.0\n"
      refute has_element?(view, "#access")
      assert has_element?(view, ~s(a[href="http://www.example.com:8080"]), "Open")

      # Others that are installed later don't follow it
      assert Homeyard.Apps.access() == "127.0.0.1"
    end

    test "changes the port of an app, and shows how that goes", %{conn: conn} do
      Homeyard.Apps.subscribe()
      :ok = Homeyard.Apps.install("working", %{}, "41070", %{})
      assert_finished({:app_finished, "working", :install, :ok})

      labels = %{
        "com.docker.compose.project" => "homeyard-working",
        "com.docker.compose.service" => "web"
      }

      {:ok, there?} = Agent.start_link(fn -> true end)

      FakeDocker.start(fn
        "GET", "/containers/json" <> _ ->
          {200,
           if(Agent.get(there?, & &1), do: [listed_container(%{"Labels" => labels})], else: [])}

        _, _ ->
          {404, %{"message" => "Not found"}}
      end)

      {:ok, view, _html} = live(conn, ~p"/manage/abc?pane=configure")
      assert has_element?(view, ~s(#port-input[value="41070"]))
      refute has_element?(view, "#port-form button")

      # What is filled in stays while the list is refreshed
      view |> form("#port-form", %{port: "99999999"}) |> render_change()
      send(view.pid, :containers_refresh)
      assert has_element?(view, ~s(#port-input[value="99999999"]))
      view |> form("#port-form", %{port: "99999999"}) |> render_submit()
      assert has_element?(view, "main [role=alert]", "Something went wrong")

      # Compose makes a new container, so there is none for a moment
      Agent.update(there?, fn _ -> false end)
      send(view.pid, {:app_progress, "working", %{step: :restarting, percent: nil}})
      send(view.pid, :containers_refresh)
      assert has_element?(view, "[role=status]", "Restarting")
      refute has_element?(view, "#gone")

      Agent.update(there?, fn _ -> true end)
      send(view.pid, {:app_finished, "working", :port, :ok})
      view |> form("#port-form", %{port: "41071"}) |> render_submit()
      assert_finished({:app_finished, "working", :port, :ok})
      assert has_element?(view, ~s(#port-input[value="41071"]))
      refute has_element?(view, "#port-form button")
      refute has_element?(view, "main [role=alert]")

      # The store has no page for it while it is installed
      assert {:error, {:live_redirect, %{to: "/manage/working"}}} = live(conn, ~p"/store/working")
    end

    test "is on one page with everything else of the app", %{conn: conn, dir: dir} do
      put_app(dir, "shop", %{login: %{password: "abc"}, website: "https://example.com"})

      container = fn id, service, more ->
        labels = %{
          "com.docker.compose.project" => "homeyard-shop",
          "com.docker.compose.service" => service
        }

        listed_container(
          Map.merge(%{"Id" => id, "Names" => ["/" <> id], "Labels" => labels}, more)
        )
      end

      containers = [
        container.("a-db", "db", %{"Ports" => []}),
        container.("shop-web", "web", %{})
      ]

      FakeDocker.start(fn
        "GET", "/containers/json" <> _ -> {200, containers}
        _, _ -> {404, %{"message" => "Not found"}}
      end)

      # The address of the app shows the container that is opened
      {:ok, view, _html} = live(conn, ~p"/manage/shop")
      assert has_element?(view, "h1", "Shop")
      assert has_element?(view, "#selected", "2 of 2 running")
      assert has_element?(view, ~s(#siblings a[aria-current="page"]), "web")
      assert has_element?(view, "#selected a", "Website")
      assert has_element?(view, "#uninstall button", "Uninstall")
      assert has_element?(view, ~s(button[phx-click="stop-project"]))

      view |> element("button", "Backups") |> render_click()
      assert has_element?(view, "#backups button", "Back up now")
      view |> element("#uninstall button") |> render_click()
      view |> element("button", "Show") |> render_click()

      # Another container of the same app leaves the page as it is
      view |> element("#siblings a", "db") |> render_click()
      assert_patch(view, ~p"/manage/a-db")
      assert has_element?(view, "h1", "Shop")
      assert has_element?(view, "#backups")
      assert has_element?(view, "button", "Uninstall and keep data")
      assert has_element?(view, "dd", "abc")
      assert has_element?(view, ~s(#container-actions button[aria-label="Stop a-db"]))

      view |> element("button", "Logs") |> render_click()
      assert has_element?(view, ~s([data-type="logs"][data-container-id="a-db"]))
    end

    test "is also there for an app without containers", %{conn: conn, dir: dir} do
      put_app(dir, "shop", %{})
      FakeDocker.start(fn _, _ -> {200, []} end)
      {:ok, view, _html} = live(conn, ~p"/manage/shop")
      assert has_element?(view, "#selected", "It has no containers now")
      assert has_element?(view, "#configure #port-input")
      assert has_element?(view, "#uninstall button", "Uninstall")
      refute has_element?(view, "button", "Logs")
      refute has_element?(view, "#gone")
    end

    test "picks the folders of an app", %{conn: conn, dir: dir} do
      [root] = Application.fetch_env!(:homeyard, Homeyard.Folders)[:roots]
      File.mkdir_p!(Path.join(root, "Music"))
      on_exit(fn -> File.rm_rf!(root) end)
      put_app(dir, "shop", %{folders: [%{path: "/music"}, %{path: "/data", data: true}]})

      start_project(%{
        "com.docker.compose.project" => "homeyard-shop",
        "com.docker.compose.service" => "web"
      })

      {:ok, view, _html} = live(conn, ~p"/manage/abc?pane=configure")
      view |> element(~s(button[aria-label="Pick a folder for /music"])) |> render_click()
      view |> element("#folder-picker button", root) |> render_click()
      view |> element("#folder-picker button", "Music") |> render_click()
      view |> element("#folder-picker button", "Use this folder") |> render_click()
      refute has_element?(view, "#folder-picker")
      assert has_element?(view, "#folders", Path.join(root, "Music"))
      assert has_element?(view, "#folders button", "Save and restart")

      send(view.pid, {:folder_picked, "/data", Path.join(root, "Music")})
      assert has_element?(view, "#confirm-move", "Move the files of Shop")
    end

    test "shows updates of an app", %{conn: conn, dir: dir} do
      labels = %{
        "com.docker.compose.project" => "homeyard-working",
        "com.docker.compose.service" => "web"
      }

      start_project(labels)
      newest = Enum.find(Homeyard.Apps.list_catalog(), &(&1.id == "working")).version
      put_app(dir, "working", %{name: "Working", version: newest})

      {:ok, view, _html} = live(conn, ~p"/manage/abc")
      {:ok, list, _html} = live(conn, ~p"/manage")
      refute has_element?(list, "#containers", "Update available")
      view |> element("#app-update button", "Check for updates") |> render_click()
      assert render_async(view) =~ "Checked just now"
      assert has_element?(view, "#app-update", "The store has no newer version")

      put_app(dir, "working", %{name: "Working", version: "0.9"})
      Homeyard.Apps.broadcast(:catalog_changed)
      assert has_element?(list, "#container-abc", "Update available")
      assert has_element?(view, "#app-update", "Version #{newest} is available")
      assert has_element?(view, "#update button", "Update")
      assert has_element?(view, "#app-update button", "Check for updates")
    end

    test "has no updates for containers that Homeyard doesn't manage", %{conn: conn} do
      start_project(%{"com.docker.compose.project" => "theirs"})
      {:ok, view, _html} = live(conn, ~p"/manage/abc")
      refute has_element?(view, "#app-update")
    end

    test "is also there for a part of an app, such as its database", %{conn: conn, dir: dir} do
      put_app(dir, "shop", %{})

      start_project(%{
        "com.docker.compose.project" => "homeyard-shop",
        "com.docker.compose.service" => "db"
      })

      {:ok, view, _html} = live(conn, ~p"/manage/abc")
      view |> element("button", "Configure") |> render_click()
      assert has_element?(view, "#configure #port-input")
    end

    test "says what to do for other containers", %{conn: conn} do
      start_project(%{"com.docker.compose.project" => "theirs"})
      {:ok, view, _html} = live(conn, ~p"/manage/abc")
      refute has_element?(view, "button", "Configure")
      view |> element("button", "Details") |> render_click()
      assert has_element?(view, ~s(a[href="/store/adopt"]), "adopt this app")
    end

    test "explains why a container without Compose has none", %{conn: conn} do
      start_project(%{})
      {:ok, view, _html} = live(conn, ~p"/manage/abc")
      refute has_element?(view, "button", "Configure")
      view |> element("button", "Details") |> render_click()
      assert has_element?(view, "dd", "Docker can't change the ports")
    end
  end

  describe "Opening apps" do
    test "only offers to open what this device can reach", %{conn: conn} do
      port = fn address ->
        %{"IP" => address, "PrivatePort" => 80, "PublicPort" => 8080, "Type" => "tcp"}
      end

      containers = [
        listed_container(%{"Id" => "local", "Ports" => [port.("127.0.0.1")]}),
        listed_container(%{"Id" => "one", "Ports" => [port.("192.168.1.5")]}),
        listed_container(%{"Id" => "both", "Ports" => [port.("127.0.0.1"), port.("192.168.1.5")]})
      ]

      FakeDocker.start(fn
        "GET", "/containers/json" <> _ -> {200, containers}
        _, _ -> {404, %{"message" => "Not found"}}
      end)

      {:ok, view, _html} = live(%{conn | host: "homeyard.home"}, ~p"/manage")
      refute has_element?(view, ~s(#container-local a[target="_blank"]))
      assert has_element?(view, ~s(#container-one a[href="http://192.168.1.5:8080"]), "Open")
      assert has_element?(view, ~s(#container-both a[href="http://192.168.1.5:8080"]), "Open")

      # It isn't from Homeyard, which can't change it then
      {:ok, view, _html} = live(%{conn | host: "homeyard.home"}, ~p"/manage/local")
      assert has_element?(view, "#access", "only opens on the server itself")
      assert has_element?(view, "#access", "http://localhost:8080")
      refute has_element?(view, "#access button")

      {:ok, view, _html} = live(%{conn | host: "localhost"}, ~p"/manage/local")
      assert has_element?(view, ~s(a[href="http://localhost:8080"]), "Open")
      refute has_element?(view, "#access")
    end
  end

  describe "Show" do
    setup [:start_docker]

    test "displays the selected container", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")
      view |> element(~s(#container-abc a[href="/manage/abc"])) |> render_click()

      assert_patch(view, ~p"/manage/abc")
      assert has_element?(view, "h1", "web")
      refute has_element?(view, "#containers")
      # A container without others has nothing to switch to
      refute has_element?(view, "#siblings")
      assert has_element?(view, "dd", "8080 → 80/tcp")

      view |> element("button", "Logs") |> render_click()
      assert has_element?(view, ~s([data-type="logs"][data-container-id="abc"]))
    end

    test "goes back to the list as it was", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")
      view |> element("button", "Not running") |> render_click()
      view |> element("#container-def a", "database") |> render_click()
      view |> element("main a", "Manage") |> render_click()
      assert_patch(view, ~p"/manage")
      assert has_element?(view, "#container-def")
      refute has_element?(view, "#container-abc")
    end

    test "opens an app from the list", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")
      assert has_element?(view, ~s(#container-abc a[target="_blank"][href*=":8080"]), "Open")
      refute has_element?(view, ~s(#container-def a[target="_blank"]))
    end

    test "only has a terminal for containers that are running", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage/abc")
      assert has_element?(view, ~s(#open-terminal[href="/terminal?container=abc"]))

      {:ok, view, _html} = live(conn, ~p"/manage/def")
      assert has_element?(view, "h1", "database")
      refute has_element?(view, "#open-terminal")
    end

    test "has a link to the terminals that are open", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage")
      refute has_element?(view, "#open-terminals")

      # In place of a shell, as this Docker has none
      {:ok, _} =
        Registry.register(Homeyard.Terminals.Registry, "one", %{started_at: DateTime.utc_now()})

      Homeyard.Terminals.broadcast_change()
      assert has_element?(view, "#open-terminals", "1 terminal")
    end

    test "opens the logs in their own window", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/manage/abc/logs")
      assert has_element?(view, ~s([data-type="logs"][data-container-id="abc"]))
    end
  end

  test "follows a container that is replaced", %{conn: conn} do
    labels = %{"com.docker.compose.project" => "shop", "com.docker.compose.service" => "web"}
    {:ok, id} = Agent.start_link(fn -> "abc" end)

    FakeDocker.start(fn
      "GET", "/containers/json" <> _ ->
        case Agent.get(id, & &1) do
          nil -> {200, []}
          id -> {200, [listed_container(%{"Id" => id, "Labels" => labels})]}
        end

      _, _ ->
        {404, %{"message" => "Not found"}}
    end)

    {:ok, view, _html} = live(conn, ~p"/manage/abc")
    Agent.update(id, fn _ -> nil end)
    send(view.pid, :containers_refresh)
    assert has_element?(view, "#gone")

    Agent.update(id, fn _ -> "new" end)
    send(view.pid, :containers_refresh)
    assert_patch(view, ~p"/manage/new")
    assert has_element?(view, "h1", "web")
  end

  test "ignores an older list that arrives late", %{conn: conn} do
    test = self()
    {:ok, docker} = Agent.start_link(fn -> {0, [listed_container()]} end)

    FakeDocker.start(fn
      "GET", "/containers/json" <> _ ->
        {count, list} =
          Agent.get_and_update(docker, fn {count, list} ->
            {{count + 1, list}, {count + 1, list}}
          end)

        # The page asks twice while it is opened, and then in the background
        if count == 3 do
          send(test, {:held, self()})
          receive do: (:answer -> :ok)
        end

        {200, list}

      _, _ ->
        {404, %{"message" => "Not found"}}
    end)

    {:ok, view, _html} = live(conn, ~p"/manage/abc")
    assert_receive {:held, held}, 5_000

    Agent.update(docker, fn {count, _list} -> {count, []} end)
    send(view.pid, :containers_refresh)
    assert has_element?(view, "#gone")

    send(held, :answer)
    render_async(view, 5_000)
    assert has_element?(view, "#gone")
  end

  test "says when Docker can't be reached", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/manage")
    assert has_element?(view, ~s([role="alert"]), "reach Docker")
  end
end
