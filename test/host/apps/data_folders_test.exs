defmodule Host.Apps.DataFoldersTest do
  # The apps and their backups are in the same folder for every test
  use Host.DataCase

  alias Host.Apps
  alias Host.FakeDocker

  setup do
    config = Application.fetch_env!(:host, Apps)
    [root] = Application.fetch_env!(:host, Host.Folders)[:roots]

    clean = fn -> Enum.each([config[:data_dir], config[:backups_dir], root], &File.rm_rf!/1) end
    clean.()

    # A catalog that can have another version
    catalog = Path.join(config[:data_dir], ".catalog")
    File.mkdir_p!(catalog)
    File.cp_r!(Path.join(config[:catalog_dir], "photos"), Path.join(catalog, "photos"))
    Application.put_env(:host, Apps, Keyword.put(config, :catalog_dir, catalog))

    on_exit(fn ->
      Application.put_env(:host, Apps, config)
      clean.()
    end)

    [a, b] =
      for name <- ["a", "b"] do
        path = Path.join(root, name)
        File.mkdir_p!(path)
        path
      end

    FakeDocker.start(fn
      "GET", "/containers/json" <> _ -> {200, []}
      "GET", "/volumes" <> _ -> {200, %{Volumes: []}}
      "DELETE", _path -> {204, ""}
    end)

    Apps.subscribe()

    %{
      a: a,
      b: b,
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

  test "are only picked when installing", %{a: a, b: b} do
    assert :ok = install(%{"/data" => a})
    assert Apps.connected_data(installed()) == %{"/data" => a}

    assert {:error, "/data of The photo app can only be" <> _} =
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
