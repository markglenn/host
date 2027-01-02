defmodule Homeyard.Apps.LinuxServerTest do
  use ExUnit.Case, async: true

  alias Homeyard.Apps.App
  alias Homeyard.Apps.LinuxServer

  @json File.read!("test/support/linuxserver.json")

  defp apps(json \\ @json) do
    {:ok, apps} = LinuxServer.parse(json)
    Map.new(apps, &{&1.id, &1})
  end

  defp server(app), do: Jason.decode!(app.compose)["services"]["server"]

  # Changes the data of one image
  defp change(name, fun) do
    @json
    |> Jason.decode!()
    |> update_in(["data", "repositories", "linuxserver"], fn images ->
      for image <- images, image["name"] == name, do: fun.(image)
    end)
    |> Jason.encode!()
  end

  test "leaves out images that need more, or have no web page" do
    # bookstack needs a database, mariadb has no page
    assert apps() |> Map.keys() |> Enum.sort() ==
             ~w(changedetection-io code-server firefox jellyfin pairdrop qbittorrent sonarr)
  end

  test "generates a Compose file with a pinned version" do
    app = apps()["sonarr"]
    assert %App{name: "Sonarr", port: 8989, source: :linuxserver} = app

    server = server(app)
    assert server["image"] == "lscr.io/linuxserver/sonarr:#{app.version}"
    assert server["ports"] == ["${APP_BIND}:${APP_PORT}:8989"]
    assert server["volumes"] == ["config:/config"]

    assert server(apps()["pairdrop"])["volumes"] == []
  end

  test "keeps folders that are needed in volumes" do
    app = apps()["jellyfin"]
    assert Enum.map(app.folders, & &1.path) == ["/data/tvshows", "/data/movies"]

    assert server(app)["volumes"] ==
             ["config:/config", "data-tvshows:/data/tvshows", "data-movies:/data/movies"]

    # Those of sonarr are optional
    assert Enum.map(apps()["sonarr"].folders, & &1.path) == ["/tv", "/downloads"]
  end

  test "makes a tagline of the description" do
    tagline = fn description ->
      apps(change("sonarr", &%{&1 | "description" => description}))["sonarr"].tagline
    end

    assert tagline.("sonarr (once NZBdrone) is a PVR. It can do more.") == "PVR"
    assert tagline.("[Sonarr] - is an app") == "App"
    assert tagline.("sonarr allows you to watch") == "Sonarr allows you to watch"
    assert tagline.("") == "Sonarr"
  end

  test "always sets a password when there is a terminal" do
    firefox = apps()["firefox"]
    assert App.desktop_category() in firefox.categories

    assert %{"CUSTOM_USER" => "admin", "PASSWORD" => "${APP_PASSWORD}"} =
             server(firefox)["environment"]

    assert firefox.login == %{username: "admin", password: "${APP_PASSWORD}"}

    assert server(apps()["code-server"])["environment"]["PASSWORD"] == "${APP_PASSWORD}"
  end

  test "describes the variables" do
    entries = fn id -> Map.new(Homeyard.Apps.Environment.list(apps()[id]), &{&1.name, &1}) end
    code = entries.("code-server")

    assert %{group: :main, secret?: true, variable: "APP_PASSWORD"} = code["PASSWORD"]
    assert %{group: :common} = code["TZ"]
    assert %{managed: "It would replace" <> _, variable: nil} = code["HASHED_PASSWORD"]

    # An example isn't a default, and one of a password isn't shown
    assert %{group: :optional, default: nil, secret?: true, example: nil} = code["SUDO_PASSWORD"]
    assert %{example: "/config/workspace", secret?: false} = code["DEFAULT_WORKSPACE"]
    assert code["PROXY_DOMAIN"].description =~ "See Documentation"

    assert %{variable: "APP_USERNAME", default: "admin"} = entries.("firefox")["CUSTOM_USER"]
    assert %{managed: "Follows the port" <> _} = entries.("qbittorrent")["WEBUI_PORT"]

    evil = [%{"name" => "A\nB", "optional" => true}, %{"name" => "A=B", "optional" => true}]
    evil = apps(change("sonarr", &put_in(&1, ["config", "env_vars"], evil)))["sonarr"]
    assert evil.environment == %{}
  end

  test "ignores data that could run something else" do
    assert apps(change("sonarr", &%{&1 | "version" => "1 @evil"})) == %{}
    assert apps(change("sonarr", &%{&1 | "name" => "../evil/image"})) == %{}
    assert apps(change("sonarr", &put_in(&1, ["config", "privileged"], true))) == %{}

    socket = %{"path" => "/var/run/docker.sock", "host_path" => "/var/run/docker.sock"}
    add = fn volume -> change("sonarr", &put_in(&1, ["config", "volumes"], [volume])) end
    assert apps(add.(Map.put(socket, "optional", false))) == %{}
    assert apps(add.(Map.put(socket, "optional", true)))["sonarr"].folders == []

    logo = change("sonarr", &%{&1 | "project_logo" => "https://x/${APP_SECRET}"})
    assert server(apps(logo)["sonarr"])["labels"]["homeyard.logo"] == "https://x/$${APP_SECRET}"
  end

  test "reports a response that isn't a list of images" do
    assert {:error, _} = LinuxServer.parse("<html>")
    assert {:error, _} = LinuxServer.parse("{}")
  end

  @tag :tmp_dir
  test "has manifests that are read back the same", %{tmp_dir: tmp_dir} do
    for {id, app} <- apps() do
      dir = Path.join(tmp_dir, id)
      File.mkdir_p!(dir)
      App.write_manifest!(app, dir)
      assert App.read(dir) == {:ok, %{app | path: dir, compose: nil}}
    end
  end
end
