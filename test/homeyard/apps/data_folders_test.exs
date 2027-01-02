defmodule Homeyard.Apps.DataFoldersTest do
  # The apps and their backups are in the same folder for every test
  use Homeyard.DataCase

  alias Homeyard.Apps
  alias Homeyard.FakeDocker

  @library %{
    "Name" => "homeyard-photos_library",
    "Labels" => %{"com.docker.compose.volume" => "library"}
  }

  # An archive ends with two empty blocks
  @archive String.duplicate("photo...", 64) <> <<0::size(1024)-unit(8)>>

  setup do
    config = Application.fetch_env!(:homeyard, Apps)
    [root] = Application.fetch_env!(:homeyard, Homeyard.Folders)[:roots]

    clean = fn -> Enum.each([config[:data_dir], config[:backups_dir], root], &File.rm_rf!/1) end
    clean.()

    # A catalog that can have another version
    catalog = Path.join(config[:data_dir], ".catalog")
    File.mkdir_p!(catalog)
    File.cp_r!(Path.join(config[:catalog_dir], "photos"), Path.join(catalog, "photos"))
    Application.put_env(:homeyard, Apps, Keyword.put(config, :catalog_dir, catalog))

    on_exit(fn ->
      Application.put_env(:homeyard, Apps, config)
      clean.()
    end)

    [a, b] =
      for name <- ["a", "b"] do
        path = Path.join(root, name)
        File.mkdir_p!(path)
        path
      end

    # What the pretend Docker has. The tests change it to let something fail.
    docker =
      start_supervised!({Agent, fn -> %{containers: [], volumes: [], archive: @archive} end})

    FakeDocker.start(fn method, path ->
      state = Agent.get(docker, & &1)

      case {method, path} do
        {"GET", "/containers/json" <> _} ->
          {200, state.containers}

        {"GET", "/volumes" <> _} ->
          {200, %{Volumes: state.volumes}}

        {"DELETE", "/volumes/" <> _} ->
          Agent.update(docker, &%{&1 | volumes: []})
          {204, ""}

        {"DELETE", _path} ->
          {204, ""}

        {"POST", "/containers/create?name=homeyard-move-photos-" <> side} ->
          {201, %{Id: side}}

        {"GET", "/containers/from/archive" <> _} ->
          {200, {:raw, state.archive}}

        {"PUT", "/containers/to/archive" <> _} ->
          {200, ""}
      end
    end)

    Apps.subscribe()

    %{
      a: a,
      b: b,
      docker: docker,
      app: Path.join(config[:data_dir], "photos"),
      catalog: Path.join(catalog, "photos")
    }
  end

  defp finish(:ok, action) do
    assert_receive {:app_finished, "photos", ^action, result}, 5_000
    result
  end

  defp install(mounts, values \\ %{}),
    do: "photos" |> Apps.install(mounts, nil, values) |> finish(:install)

  defp uninstall(opts \\ []), do: "photos" |> Apps.uninstall(opts) |> finish(:uninstall)

  defp installed, do: Enum.find(Apps.list_installed(), &(&1.id == "photos"))
  defp connected, do: Apps.connected_folders(installed())
  defp compose(app), do: YamlElixir.read_from_file!(Path.join(app, "docker-compose.yml"))

  defp new_version(catalog, from \\ "nothing", to \\ "nothing") do
    file = Path.join(catalog, "app.yml")
    text = file |> File.read!() |> String.replace("1.0", "1.1") |> String.replace(from, to)
    File.write!(file, text)
  end

  test "keep the Compose file as it is without a folder", %{app: app, catalog: catalog} do
    assert :ok = install(%{})
    file = "docker-compose.yml"
    assert File.read!(Path.join(app, file)) == File.read!(Path.join(catalog, file))
  end

  test "aren't changed without their files", %{a: a, b: b} do
    assert :ok = install(%{"/data" => a})
    assert Apps.connected_data(installed()) == %{"/data" => a}

    assert {:error, "/data of The photo app can only be changed by moving" <> _} =
             Apps.connect_folders("photos", %{"/data" => b})

    assert {:error, _} = Apps.connect_folders("photos", %{})

    # Other folders can still be changed
    both = %{"/data" => a, "/extra" => b}
    assert :ok = "photos" |> Apps.connect_folders(both) |> finish(:connect)
    assert connected() == both
  end

  test "can't be picked later either", %{a: a} do
    assert :ok = install(%{})
    assert {:error, _} = Apps.connect_folders("photos", %{"/data" => a})
  end

  defp move(path), do: Apps.move_folder("photos", "/data", path)
  defp put_docker(docker, change), do: Agent.update(docker, &Map.merge(&1, change))
  defp log(app), do: File.read!(app <> ".log")

  test "are moved from Docker to a folder", %{a: a, b: b, app: app, docker: docker} do
    assert :ok = install(%{"/extra" => b})
    put_docker(docker, %{volumes: [@library]})
    assert Apps.old_volumes(installed()) == %{}

    assert :ok = a |> move() |> finish(:move)
    assert_received {:docker_upload, "/containers/to/archive" <> _, @archive}
    assert connected() == %{"/data" => a, "/extra" => b}
    assert "cache:/cache" in compose(app)["services"]["server"]["volumes"]

    # It was stopped, and stays that way
    assert log(app) =~ "up --no-start"
    refute File.exists?(Path.join(Path.dirname(app), ".moving-photos"))

    # The old files are only deleted when asked to
    refute_received {:docker, "DELETE", "/volumes/" <> _}
    assert Apps.old_volumes(installed()) == %{"/data" => "homeyard-photos_library"}
    assert {:error, :not_found} = Apps.delete_old_volume("photos", "/extra")
    assert :ok = Apps.delete_old_volume("photos", "/data")
    assert_received {:docker, "DELETE", "/volumes/homeyard-photos_library"}
    assert Apps.old_volumes(installed()) == %{}
  end

  test "are moved to another folder", %{a: a, b: b} do
    photo = Path.join(a, "photo.jpg")
    File.write!(photo, "photo")
    assert :ok = install(%{"/data" => a})
    assert :ok = b |> move() |> finish(:move)
    assert connected() == %{"/data" => b}
    assert File.read!(photo) == "photo"
  end

  test "are only moved to an empty folder outside of the old one", %{a: a, b: b} do
    assert :ok = install(%{"/data" => a})
    inside = Path.join(a, "inside")
    File.mkdir_p!(inside)
    File.write!(Path.join(b, ".hidden"), "")

    assert {:error, "The files are already" <> _} = move(a)
    assert {:error, message} = move(inside)
    assert message =~ "is inside the folder"
    assert {:error, message} = move(b)
    assert message =~ "isn't empty"
    assert {:error, _} = move("/etc")
    assert {:error, message} = Apps.move_folder("photos", "/extra", b)
    assert message =~ "has no files in /extra"
    assert {:error, :not_found} = Apps.move_folder("other", "/data", b)
  end

  test "stay in use when moving them fails", %{a: a, b: b, app: app, docker: docker} do
    assert :ok = install(%{"/data" => a})
    before = File.read!(Path.join(app, "docker-compose.yml"))

    # Docker stopped halfway
    put_docker(docker, %{archive: String.duplicate("photo...", 64)})
    assert {:error, message} = b |> move() |> finish(:move)
    assert message =~ "couldn't read all data"
    assert message =~ "still uses its files in the old place"
    assert File.read!(Path.join(app, "docker-compose.yml")) == before

    # The app doesn't start with the new one
    put_docker(docker, %{archive: @archive})
    unmountable = Path.join(Path.dirname(a), "unmountable")
    File.mkdir_p!(unmountable)
    assert {:error, message} = unmountable |> move() |> finish(:move)
    assert message =~ "invalid mount config"
    assert File.read!(Path.join(app, "docker-compose.yml")) == before

    # Someone started it, so files can have changed since they were copied
    put_docker(docker, %{
      containers: [
        %{
          "Id" => "photos",
          "Created" => 0,
          "Ports" => [],
          "Names" => ["/homeyard-photos-server-1"],
          "Image" => "working",
          "State" => "running",
          "Status" => "Up",
          "Labels" => %{"com.docker.compose.project" => "homeyard-photos"}
        }
      ]
    })

    assert {:error, message} = b |> move() |> finish(:move)
    assert message =~ "was started while its files were copied"
    assert connected() == %{"/data" => a}
    refute File.exists?(Path.join(Path.dirname(app), ".moving-photos"))
  end

  test "start again when Homeyard was stopped while moving", %{a: a, app: app} do
    assert :ok = install(%{"/data" => a})
    marker = Path.join(Path.dirname(app), ".moving-photos")
    File.touch!(marker)
    Apps.resume_interrupted()
    assert :ok = finish(:ok, :move)
    assert log(app) |> String.split("\n", trim: true) |> List.last() =~ "up --detach"
    refute File.exists?(marker)
    assert connected() == %{"/data" => a}
  end

  test "stay with other variables and versions", %{a: a, app: app, catalog: catalog} do
    assert :ok = install(%{"/data" => a}, %{"LEVEL" => "high"})
    assert connected() == %{"/data" => a}
    assert compose(app)["services"]["server"]["environment"]["LEVEL"] == "${APP_ENV_LEVEL}"

    assert :ok = "photos" |> Apps.change_values(%{}) |> finish(:configure)
    assert connected() == %{"/data" => a}
    assert compose(app)["services"]["server"]["environment"]["LEVEL"] == "low"

    new_version(catalog)
    assert :ok = "photos" |> Apps.update(backup: false) |> finish(:update)
    assert installed().version == "1.1"
    assert connected() == %{"/data" => a}
  end

  test "refuse a version that can't use them", %{a: a, catalog: catalog} do
    assert :ok = install(%{"/data" => a})
    new_version(catalog, "path: /data", "path: /other")

    assert {:error, "Version 1.1 can't use your folder for /data"} =
             "photos" |> Apps.update() |> finish(:update)

    assert installed().version == "1.0"
    assert connected() == %{"/data" => a}
  end

  test "are remembered when data is kept, and never deleted", %{a: a} do
    photo = Path.join(a, "photo.jpg")
    File.write!(photo, "photo")

    assert :ok = install(%{"/data" => a})
    assert :ok = uninstall()
    assert Apps.kept_folders("photos") == %{"/data" => a}

    assert :ok = install(Apps.kept_folders("photos"))
    assert Apps.kept_folders("photos") == %{}
    assert :ok = uninstall(delete_data: true)
    assert Apps.kept_folders("photos") == %{}
    assert File.read!(photo) == "photo"

    assert :ok = install(%{})
    assert :ok = uninstall()
    assert Apps.kept_folders("photos") == %{"/data" => nil}
  end

  test "go back to where they were for a backup", %{a: a, b: b} do
    assert :ok = install(%{"/data" => a, "/extra" => a})
    assert :ok = "photos" |> Apps.backup() |> finish(:backup)
    [backup] = Apps.list_backups("photos")
    assert :ok = uninstall(delete_data: true)

    # Others are about this machine, and stay
    assert :ok = install(%{"/data" => b, "/extra" => b})
    assert :ok = "photos" |> Apps.restore(backup.id) |> finish(:restore)
    assert connected() == %{"/data" => a, "/extra" => b}

    # The app would be without its files
    assert :ok = uninstall(delete_data: true)
    File.rm_rf!(a)
    assert {:error, message} = "photos" |> Apps.restore(backup.id) |> finish(:restore)
    assert message =~ "The files of The photo app were in #{a}"
    assert installed() == nil
  end
end
