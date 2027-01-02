defmodule HomeyardWeb.ImageUpdatesTest do
  # Not async, as the Docker socket is replaced for the whole app
  use HomeyardWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Homeyard.Apps
  alias Homeyard.Apps.ImageUpdates
  alias Homeyard.FakeService

  setup do
    dir = Application.fetch_env!(:homeyard, Apps)[:data_dir]
    backups = Application.fetch_env!(:homeyard, Apps)[:backups_dir]
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    on_exit(fn -> Enum.each([dir, backups], &File.rm_rf!/1) end)

    test = self()
    # What the registry has
    {:ok, registry} = Agent.start_link(fn -> %{status: 200, digest: "sha256:new", tags: []} end)

    url =
      FakeService.start(fn conn ->
        send(test, {:asked, conn.method, conn.request_path})
        now = Agent.get(registry, & &1)

        if conn.method == "HEAD",
          do: {now.status, "", [{"docker-content-digest", now.digest}]},
          else: {200, %{tags: now.tags}}
      end)

    # What is on this machine
    {:ok, docker} =
      Agent.start_link(fn -> %{tag: "latest", digest: "sha256:old", more: false} end)

    repo = String.replace_prefix(url, "http://", "") <> "/shop"

    Homeyard.FakeDocker.start(fn
      "GET", "/volumes" <> _ ->
        {200, %{Volumes: []}}

      "GET", "/containers/json" <> _ ->
        {200,
         for id <- if(Agent.get(docker, & &1.more), do: ["abc", "def"], else: ["abc"]) do
           %{
             "Id" => id,
             "Names" => ["/homeyard-shop-web-1"],
             "Image" => "shop",
             "ImageID" => "sha256:image",
             "State" => "running",
             "Status" => "Up",
             "Ports" => [],
             "Labels" => %{"com.docker.compose.project" => "homeyard-shop"}
           }
         end}

      "GET", "/containers/def/json" ->
        {200,
         %{"Id" => "def", "Image" => "sha256:image", "Config" => %{"Image" => repo <> ":other"}}}

      "GET", "/containers/abc/json" ->
        name = "#{repo}:#{Agent.get(docker, & &1.tag)}"
        {200, %{"Id" => "abc", "Image" => "sha256:image", "Config" => %{"Image" => name}}}

      "GET", "/images/sha256:image/json" ->
        {200,
         %{
           "RepoDigests" => ["#{repo}@#{Agent.get(docker, & &1.digest)}"],
           "Config" => %{
             "Labels" => %{"org.opencontainers.image.source" => "https://github.com/me/shop.git"}
           }
         }}

      _method, _path ->
        {404, %{message: "not found"}}
    end)

    app = Path.join(dir, "shop")
    File.mkdir_p!(app)
    manifest = %{id: "shop", name: "Shop", version: "latest", tagline: "Mine", source: "compose"}
    File.write!(Path.join(app, "app.yml"), Jason.encode!(manifest))
    File.write!(Path.join(app, "docker-compose.yml"), "{}")
    File.write!(Path.join(app, "compose.original.yml"), "services: {web: {image: shop}}")
    File.write!(Path.join(app, ".env"), "APP_BIND=127.0.0.1\n")
    File.write!(Path.join(dir, "variables.json"), "{}")
    File.write!(Path.join(dir, "config.json"), ~s({"services": {"web": {"image": "shop"}}}))

    path = Path.join(dir, ".images.json")
    server = start_supervised!({ImageUpdates, name: nil, path: path})
    Apps.subscribe()
    %{server: server, registry: registry, docker: docker, repo: repo, path: path}
  end

  test "sees that a tag is for another image now", %{server: server} = context do
    :ok = ImageUpdates.check(server)
    image = context.repo <> ":latest"

    assert ImageUpdates.list(server) == %{
             "shop" => [
               %{
                 image: image,
                 moved: true,
                 version: nil,
                 major: false,
                 changes_url: "https://github.com/me/shop/releases"
               }
             ]
           }

    assert_receive {:asked, "HEAD", "/v2/shop/manifests/latest"}
    assert_receive :catalog_changed

    # It was updated. The registry was only just asked, so that isn't done again
    Agent.update(context.docker, &%{&1 | digest: "sha256:new"})
    :ok = ImageUpdates.check(server)
    assert ImageUpdates.list(server) == %{}
    refute_received {:asked, _, _}
  end

  test "sees newer versions", %{server: server, docker: docker, registry: registry} do
    Agent.update(docker, &%{&1 | tag: "1.2.0", digest: "sha256:new"})
    Agent.update(registry, &%{&1 | tags: ["latest", "1.2.0", "2.0.0"]})
    :ok = ImageUpdates.check(server)

    assert %{"shop" => [%{moved: false, version: "2.0.0", major: true}]} =
             ImageUpdates.list(server)
  end

  test "remembers the answers, also when the registry has had enough", context do
    :ok = ImageUpdates.check(context.server)
    Agent.update(context.registry, &%{&1 | status: 429})

    # As if it was asked long ago
    [{name, answer}] = context.path |> File.read!() |> Jason.decode!() |> Map.to_list()
    File.write!(context.path, Jason.encode!(%{name => %{answer | "asked" => 0, "next" => 0}}))
    stop_supervised!(ImageUpdates)
    server = start_supervised!({ImageUpdates, name: nil, path: context.path})

    :ok = ImageUpdates.check(server)
    assert %{"shop" => [%{moved: true}]} = ImageUpdates.list(server)
    assert %{^name => %{"limited" => true}} = context.path |> File.read!() |> Jason.decode!()

    for _ <- 1..2, do: assert_receive({:asked, "HEAD", _})
    :ok = ImageUpdates.check(server)
    refute_received {:asked, _, _}
  end

  # As by the timer, which waits for a while before the next one
  defp check_by_itself(server) do
    send(server, :check)
    %{task: task} = :sys.get_state(server)
    ref = Process.monitor(task.pid)
    assert_receive {:DOWN, ^ref, _, _, _}, 5_000
    :sys.get_state(server)
  end

  test "asks for one image at a time by itself", %{server: server, docker: docker} = context do
    Agent.update(docker, &%{&1 | more: true})
    %{answers: answers} = check_by_itself(server)
    assert map_size(answers) == 1
    assert_received {:asked, "HEAD", first}
    refute_received {:asked, _, _}

    %{answers: answers} = check_by_itself(server)
    assert map_size(answers) == 2
    assert_received {:asked, "HEAD", second}
    assert first != second

    for {_name, %{"asked" => asked, "next" => next}} <- answers,
        do: assert((next - asked) in (20 * 3600)..(28 * 3600))

    # That was all for today
    check_by_itself(server)
    refute_received {:asked, _, _}

    # Everything waits once the registry has had enough
    Agent.update(context.registry, &%{&1 | status: 429})
    :sys.replace_state(server, &%{&1 | answers: %{}})
    %{answers: answers} = check_by_itself(server)
    assert [%{"limited" => true}, %{"limited" => true}] = Map.values(answers)
    assert_received {:asked, "HEAD", _}
    refute_received {:asked, _, _}
  end

  test "shows an update in the store, and installs it", %{conn: conn} do
    :ok = ImageUpdates.check()
    {:ok, view, _html} = live(conn, ~p"/store")
    assert has_element?(view, "#updates", "1 update available")
    refute has_element?(view, "#updates button")
    assert has_element?(view, "#app-shop", "Update available")

    {:ok, view, _html} = live(conn, ~p"/manage")
    assert has_element?(view, "#container-abc", "Update available")
    {:ok, view, _html} = live(conn, ~p"/manage/abc")
    assert has_element?(view, "#app-update", "A newer image is available")

    {:ok, view, _html} = live(conn, ~p"/store/shop")
    assert has_element?(view, "#image-updates", "newer image")
    assert has_element?(view, ~s(#update a[href="https://github.com/me/shop/releases"]))

    view |> element("#update button", "Skip the backup") |> render_click()
    assert_receive {:app_finished, "shop", :edit, :ok}, 5_000
  end

  test "leaves a newer version to the user", %{conn: conn, docker: docker, registry: registry} do
    Agent.update(docker, &%{&1 | tag: "1.2.0", digest: "sha256:new"})
    Agent.update(registry, &%{&1 | tags: ["1.3.0"]})
    :ok = ImageUpdates.check()

    {:ok, view, _html} = live(conn, ~p"/store/shop")
    assert has_element?(view, "#image-updates", "Version 1.3.0 is out")
    assert has_element?(view, ~s(#update a[href="/store/shop/edit"]))
    refute has_element?(view, "#update button")
  end
end
