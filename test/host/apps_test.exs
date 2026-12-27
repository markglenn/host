defmodule Host.AppsTest do
  # The apps are installed in the same folder for every test
  use ExUnit.Case, async: false

  alias Host.Apps
  alias Host.Apps.App

  setup do
    data_dir = Application.fetch_env!(:host, Apps)[:data_dir]
    File.rm_rf!(data_dir)
    on_exit(fn -> File.rm_rf!(data_dir) end)

    Apps.subscribe()
    %{data_dir: data_dir}
  end

  defp install(id) do
    assert :ok = Apps.install(id)
    assert_receive {:app_finished, ^id, :install, result}, 5_000
    result
  end

  defp commands(data_dir, id), do: File.read!(Path.join(data_dir, "#{id}.log"))

  test "installs an app and reports the progress", %{data_dir: data_dir} do
    assert :ok = install("working")

    assert_received {:app_progress, "working", %{step: :preparing}}
    assert_received {:app_progress, "working", %{step: :downloading, percent: 50}}
    assert_received {:app_progress, "working", %{step: :downloading, percent: 100}}
    assert_received {:app_progress, "working", %{step: :starting}}

    # A layer that showed up later didn't move it back
    refute_received {:app_progress, "working", %{percent: 25}}

    assert [%App{id: "working"} = app] = Apps.list_installed()
    assert Apps.list_operations() == %{}
    assert commands(data_dir, "working") =~ "up --detach"
    assert %{username: "admin", password: <<_::binary-size(24)>>} = Apps.login(app)
    assert File.stat!(Path.join(data_dir, "working/.env")).mode |> Bitwise.band(0o777) == 0o600

    assert {:error, :already_installed} = Apps.install("working")
  end

  test "cleans up after an install that failed", %{data_dir: data_dir} do
    assert {:error, "pull access denied"} = install("broken")

    assert Apps.list_installed() == []
    refute File.exists?(Path.join(data_dir, "broken"))
    assert commands(data_dir, "broken") =~ "down --remove-orphans"
    refute commands(data_dir, "broken") =~ "--volumes"
  end

  test "only deletes the data when asked to", %{data_dir: data_dir} do
    install("working")
    [app] = Apps.list_installed()
    login = Apps.login(app)

    assert :ok = Apps.uninstall("working")
    assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000
    assert Apps.list_installed() == []
    refute commands(data_dir, "working") =~ "--volumes"

    # The data that was kept needs the same password
    install("working")
    [app] = Apps.list_installed()
    assert Apps.login(app) == login

    assert :ok = Apps.uninstall("working", delete_data: true)
    assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000
    assert commands(data_dir, "working") =~ "--volumes"
  end

  test "picks another port when it is in use", %{data_dir: data_dir} do
    {:ok, socket} = :gen_tcp.listen(41_000, ip: {127, 0, 0, 1})
    install("working")
    :gen_tcp.close(socket)

    assert File.read!(Path.join(data_dir, "working/.env")) =~ "APP_PORT=41001"
  end

  test "gives apps that are installed at the same time their own port", %{data_dir: data_dir} do
    assert :ok = Apps.install("working")
    assert :ok = Apps.install("other")
    assert_receive {:app_finished, "working", :install, :ok}, 5_000
    assert_receive {:app_finished, "other", :install, :ok}, 5_000

    ports =
      for id <- ["working", "other"],
          do: Regex.run(~r/APP_PORT=\d+/, File.read!(Path.join(data_dir, "#{id}/.env")))

    assert ports == Enum.uniq(ports)
  end

  describe "folders" do
    setup do
      [root] = Application.fetch_env!(:host, Host.Folders)[:roots]
      File.rm_rf!(root)
      on_exit(fn -> File.rm_rf!(root) end)
      for name <- ["tv", "$HOME", "unmountable"], do: File.mkdir_p!(Path.join(root, name))
      %{root: root}
    end

    defp connect(mounts) do
      assert :ok = Apps.connect_folders("sonarr", mounts)
      assert_receive {:app_finished, "sonarr", :connect, result}, 5_000
      result
    end

    test "are connected when installing, and changed later", %{data_dir: data_dir, root: root} do
      tv = %{"/tv" => Path.join(root, "tv")}
      assert :ok = Apps.install("sonarr", tv)
      assert_receive {:app_finished, "sonarr", :install, :ok}, 5_000
      [app] = Apps.list_installed()
      assert Apps.connected_folders(app) == tv

      # A name that Compose could take for a variable
      downloads = %{"/downloads" => Path.join(root, "$HOME")}
      assert :ok = connect(downloads)
      assert Apps.connected_folders(app) == downloads

      compose = Path.join(data_dir, "sonarr/docker-compose.yml")
      assert File.read!(compose) =~ "$$HOME"
      assert File.read!(compose) =~ "config:/config"

      # Goes back to what worked
      assert {:error, "invalid mount config"} =
               connect(%{"/tv" => Path.join(root, "unmountable")})

      assert Apps.connected_folders(app) == downloads

      assert :ok = connect(%{})
      assert Apps.connected_folders(app) == %{}
    end

    test "are refused when they aren't allowed", %{root: root} do
      assert {:error, _} = Apps.install("sonarr", %{"/tv" => "/etc"})
      assert {:error, _} = Apps.install("sonarr", %{"/tv" => root})
      assert {:error, _} = Apps.install("sonarr", %{"/etc" => Path.join(root, "tv")})
      assert Apps.list_operations() == %{}
    end
  end

  test "refuses ids that aren't in the catalog" do
    assert {:error, :not_found} = Apps.install("../working")
    assert {:error, :not_found} = Apps.uninstall("working")
  end

  test "every app in the real catalog is valid" do
    paths = Path.wildcard(Application.app_dir(:host, "priv/catalog/*"))
    assert paths != []

    for path <- paths do
      assert {:ok, %App{}} = App.read(path)
      assert File.exists?(Path.join(path, "docker-compose.yml"))
    end
  end
end
