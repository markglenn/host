defmodule Homeyard.AppsTest do
  # The apps are installed in the same folder for every test
  use Homeyard.DataCase

  alias Homeyard.Apps
  alias Homeyard.Apps.App

  setup do
    data_dir = Application.fetch_env!(:homeyard, Apps)[:data_dir]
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
    # Compose leaves a volume that the app doesn't use anymore
    Homeyard.FakeDocker.start(fn
      "GET", "/volumes" <> _ -> {200, %{Volumes: [%{Name: "homeyard-working_unused"}]}}
      "DELETE", "/volumes/homeyard-working_unused" -> {204, ""}
    end)

    install("working")
    [app] = Apps.list_installed()
    login = Apps.login(app)

    assert :ok = Apps.uninstall("working")
    assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000
    assert Apps.list_installed() == []
    refute commands(data_dir, "working") =~ "--volumes"
    assert commands(data_dir, "working") =~ "image rm working\n"
    refute_received {:docker, "DELETE", _}

    # The data that was kept needs the same password
    install("working")
    [app] = Apps.list_installed()
    assert Apps.login(app) == login

    assert :ok = Apps.uninstall("working", delete_data: true)
    assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000
    assert commands(data_dir, "working") =~ "--volumes"
    assert_received {:docker, "DELETE", "/volumes/homeyard-working_unused"}
  end

  test "keeps an image that wasn't downloaded for the app", %{data_dir: data_dir} do
    install("working")

    File.write!(Path.join(data_dir, "working/docker-compose.yml"), """
    services: {a: {image: mine, pull_policy: never}, b: {image: theirs}}
    """)

    assert :ok = Apps.uninstall("working")
    assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000
    assert commands(data_dir, "working") =~ "image rm theirs\n"
    refute commands(data_dir, "working") =~ "image rm mine"
  end

  test "picks another port when it is in use", %{data_dir: data_dir} do
    {:ok, socket} = :gen_tcp.listen(41_000, ip: {127, 0, 0, 1})
    install("working")
    :gen_tcp.close(socket)

    assert File.read!(Path.join(data_dir, "working/.env")) =~ "APP_PORT=41001"
  end

  test "uses the port that was picked, and changes it later", %{data_dir: data_dir} do
    assert {:error, "Use a number" <> _} = Apps.install("working", %{}, "abc")
    assert :ok = Apps.install("working", %{}, "41060")
    assert_receive {:app_finished, "working", :install, :ok}, 5_000
    install("other")
    [other, working] = Apps.list_installed() |> Enum.sort_by(& &1.id)
    assert Apps.port(working) == "41060"

    # That one may be stopped, but still needs it
    assert {:error, "Port " <> _} = Apps.change_port("working", Apps.port(other))
    assert {:error, "Use a number" <> _} = Apps.change_port("working", "0")
    assert {:error, :not_found} = Apps.change_port("gone", "41061")

    before = File.read!(Path.join(data_dir, "working/.env"))
    assert :ok = Apps.change_port("working", " 41061 ")
    assert_receive {:app_finished, "working", :port, :ok}, 5_000
    env = File.read!(Path.join(data_dir, "working/.env"))
    assert env == String.replace(before, "41060", "41061")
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

  describe "an app on the network of the machine" do
    setup %{data_dir: data_dir} do
      config = Application.fetch_env!(:homeyard, Apps)
      on_exit(fn -> Application.put_env(:homeyard, Apps, config) end)
      catalog = Path.join(data_dir, ".test-catalog")
      File.mkdir_p!(catalog)

      for id <- ["working", "other"],
          do: File.cp_r!(Path.join(config[:catalog_dir], id), Path.join(catalog, id))

      File.write!(Path.join(catalog, "working/app.yml"), "\nhost_network: true\n", [:append])
      Application.put_env(:homeyard, Apps, Keyword.put(config, :catalog_dir, catalog))
    end

    test "always has its own port and access", %{data_dir: data_dir} do
      assert :ok = Apps.install("working", %{}, "41060")
      assert_receive {:app_finished, "working", :install, :ok}, 5_000
      assert [%App{host_network: true} = app] = Apps.list_installed()
      assert Apps.port(app) == "41000"
      assert {:error, :not_found} = Apps.change_port("working", "41061")

      Apps.put_access("0.0.0.0")
      assert Apps.list_other_access() == []

      # Another app doesn't get the same one
      install("other")
      refute File.read!(Path.join(data_dir, "other/.env")) =~ "APP_PORT=41000\n"
    end

    test "is refused when its port is taken" do
      {:ok, socket} = :gen_tcp.listen(41_000, ip: {127, 0, 0, 1})
      assert {:error, "The working app can only use port 41000" <> _} = Apps.install("working")
      :gen_tcp.close(socket)
      assert Apps.list_installed() == []
    end
  end

  describe "access" do
    defp env(data_dir, id), do: File.read!(Path.join(data_dir, "#{id}/.env"))

    test "is changed for installed apps when asked to", %{data_dir: data_dir} do
      install("working")
      before = env(data_dir, "working")
      assert before =~ "APP_BIND=127.0.0.1\n"
      assert Apps.list_other_access() == []

      assert {:error, :not_found} = Apps.put_access("1.2.3.4")
      assert :ok = Apps.put_access("0.0.0.0")
      assert env(data_dir, "working") == before
      assert [%App{id: "working"}] = Apps.list_other_access()

      assert :ok = Apps.apply_access("working")
      assert_receive {:app_finished, "working", :access, :ok}, 5_000
      assert Apps.list_other_access() == []

      # Everything else is kept, and still private
      assert env(data_dir, "working") ==
               String.replace(before, "APP_BIND=127.0.0.1", "APP_BIND=0.0.0.0")

      assert File.stat!(Path.join(data_dir, "working/.env")).mode |> Bitwise.band(0o777) == 0o600

      install("other")
      assert env(data_dir, "other") =~ "APP_BIND=0.0.0.0\n"
    end

    test "is put back when the app doesn't start with it", %{data_dir: data_dir} do
      install("working")
      before = env(data_dir, "working")
      File.write!(Path.join(data_dir, "working/docker-compose.yml"), "# unmountable")

      Apps.put_access("0.0.0.0")
      assert :ok = Apps.apply_access("working")
      assert_receive {:app_finished, "working", :access, {:error, "invalid mount config"}}, 5_000
      assert env(data_dir, "working") == before
    end
  end

  describe "updates" do
    setup do
      # Updating makes a backup, of an app without volumes or containers
      backups_dir = Application.fetch_env!(:homeyard, Apps)[:backups_dir]
      File.rm_rf!(backups_dir)
      on_exit(fn -> File.rm_rf!(backups_dir) end)

      Homeyard.FakeDocker.start(fn
        "GET", "/volumes" <> _ -> {200, %{Volumes: []}}
        "GET", "/containers/json" <> _ -> {200, []}
      end)

      :ok
    end

    # Makes it look like an older version was installed
    defp install_older(id, data_dir, version \\ "0.9") do
      install(id)
      path = Path.join(data_dir, id)
      [app] = Apps.list_installed()

      for file <- ["app.yml", "docker-compose.yml"] do
        file = Path.join(path, file)
        File.write!(file, file |> File.read!() |> String.replace(app.version, version))
      end

      path
    end

    defp update(id) do
      assert :ok = Apps.update(id)
      assert_receive {:app_finished, ^id, :update, result}, 5_000
      result
    end

    test "aren't there for the same version" do
      install("working")
      assert Apps.list_updates() == %{}
      assert {:error, :not_found} = Apps.update("working")
    end

    test "keep the port, passwords and folders", %{data_dir: data_dir} do
      [root] = Application.fetch_env!(:homeyard, Homeyard.Folders)[:roots]
      File.mkdir_p!(Path.join(root, "tv"))
      on_exit(fn -> File.rm_rf!(root) end)
      tv = %{"/tv" => Path.join(root, "tv")}

      path = install_older("sonarr", data_dir)
      assert :ok = Apps.connect_folders("sonarr", tv)
      assert_receive {:app_finished, "sonarr", :connect, :ok}, 5_000

      # As installed by a version of Homeyard that didn't have this variable
      env = File.read!(Path.join(path, ".env"))
      File.write!(Path.join(path, ".env"), String.replace(env, ~r/APP_UID=\d+\n/, ""))

      assert %{"sonarr" => {:available, %App{version: version}}} = Apps.list_updates()
      assert :ok = update("sonarr")

      assert [%App{version: ^version} = app] = Apps.list_installed()
      assert Apps.list_updates() == %{}
      assert Apps.connected_folders(app) == tv
      assert File.read!(Path.join(path, ".env")) == env
      assert File.read!(Path.join(path, "docker-compose.yml")) =~ "sonarr:#{version}"

      log = commands(data_dir, "sonarr")
      assert commands(data_dir, ".new-sonarr") =~ ~r/ pull\n\z/
      refute File.exists?(Path.join(data_dir, ".new-sonarr"))
      assert log =~ "image rm lscr.io/linuxserver/sonarr:0.9\n"
      refute log =~ "down"
    end

    test "stay with the source that an app is from", %{data_dir: data_dir} do
      install_older("sonarr", data_dir)

      # The store gets a Sonarr of its own
      config = Application.fetch_env!(:homeyard, Apps)
      catalog = Path.join(data_dir, ".catalog")
      File.mkdir_p!(catalog)
      File.cp_r!(Path.join(config[:catalog_dir], "working"), Path.join(catalog, "sonarr"))
      manifest = Path.join(catalog, "sonarr/app.yml")
      File.write!(manifest, manifest |> File.read!() |> String.replace("working", "sonarr"))
      Application.put_env(:homeyard, Apps, Keyword.put(config, :catalog_dir, catalog))
      on_exit(fn -> Application.put_env(:homeyard, Apps, config) end)

      assert %App{source: :homeyard} = Enum.find(Apps.list_catalog(), &(&1.id == "sonarr"))
      assert %{"sonarr" => {:available, %App{source: :linuxserver}}} = Apps.list_updates()
      assert :ok = update("sonarr")
      assert [%App{source: :linuxserver}] = Apps.list_installed()
      assert Apps.list_updates() == %{}
    end

    test "leave the app alone when the download fails", %{data_dir: data_dir} do
      path = install_older("sonarr", data_dir)
      files = for file <- ["app.yml", "docker-compose.yml", ".env"], do: Path.join(path, file)
      before = Enum.map(files, &File.read!/1)
      File.write!(Path.join(data_dir, "unavailable"), "")
      log = commands(data_dir, "sonarr")

      assert {:error, "manifest unknown"} = update("sonarr")
      assert Enum.map(files, &File.read!/1) == before

      # It wasn't restarted
      assert commands(data_dir, "sonarr") == log
      assert Apps.list_backups("sonarr") == []
      assert %{"sonarr" => {:available, _}} = Apps.list_updates()
    end

    test "go back when the new version can't start", %{data_dir: data_dir} do
      [root] = Application.fetch_env!(:homeyard, Homeyard.Folders)[:roots]
      File.mkdir_p!(Path.join(root, "unmountable"))
      on_exit(fn -> File.rm_rf!(root) end)
      path = install_older("sonarr", data_dir)

      compose = Path.join(path, "docker-compose.yml")
      mounts = %{"/tv" => Path.join(root, "unmountable")}
      {:ok, folder} = Homeyard.Apps.Mounts.folder("/tv")
      older = Homeyard.Apps.Mounts.connect(File.read!(compose), [folder], mounts)
      File.write!(compose, older)

      # The old version has it too, so going back fails as well
      assert {:error, "invalid mount config" <> _} = update("sonarr")
      assert File.read!(compose) == older
      assert [%App{version: "0.9"}] = Apps.list_installed()
      refute commands(data_dir, "sonarr") =~ "image rm"
    end

    test "don't skip a major version for apps that can't" do
      app = %App{id: "a", name: "A", version: "v33.0.2-ls4", tagline: "", port: 1}
      to = &%{app | version: &1, major_steps: true}

      assert App.update(app, to.("34.1.0")) == :available
      assert App.update(app, to.("33.0.3")) == :available
      assert App.update(app, to.("35.0.0")) == :blocked
      assert App.update(app, %{to.("35.0.0") | major_steps: false}) == :available
      assert App.update(app, %{to.("34.0.0") | source: :linuxserver}) == nil
      assert App.update(app, app) == nil
      assert App.update(app, nil) == nil
    end
  end

  describe "folders" do
    setup do
      [root] = Application.fetch_env!(:homeyard, Homeyard.Folders)[:roots]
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

  describe "variables" do
    setup do
      dir = Application.fetch_env!(:homeyard, Apps)[:backups_dir]
      File.rm_rf!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      Homeyard.FakeDocker.start(fn
        "GET", "/volumes" <> _ -> {200, %{Volumes: []}}
        "GET", "/containers/json" <> _ -> {200, []}
      end)
    end

    defp install(id, values) do
      with :ok <- Apps.install(id, %{}, nil, values) do
        assert_receive {:app_finished, ^id, :install, result}, 5_000
        result
      end
    end

    defp server(data_dir, id) do
      path = Path.join([data_dir, id, "docker-compose.yml"])
      YamlElixir.read_from_file!(path)["services"]["server"]["environment"]
    end

    test "are chosen when installing, and stay after an update", %{data_dir: data_dir} do
      values = %{
        "CUSTOM_USER" => "mark",
        "PASSWORD" => "it's $HOME #1",
        "PUID" => " ",
        "TZ" => "Asia/Tokyo"
      }

      assert :ok = install("firefox", values)
      [app] = Apps.list_installed()
      assert Apps.login(app) == %{username: "mark", password: "it's $HOME #1"}

      expected = %{
        "CUSTOM_USER" => "${APP_USERNAME}",
        "PASSWORD" => "${APP_PASSWORD}",
        "PUID" => "${APP_UID}",
        "PGID" => "${APP_GID}",
        "TZ" => "${APP_TIMEZONE}"
      }

      assert server(data_dir, "firefox") == expected
      assert env(data_dir, "firefox") =~ "APP_TIMEZONE=Asia/Tokyo\n"

      for file <- ["app.yml", "docker-compose.yml"] do
        file = Path.join([data_dir, "firefox", file])
        File.write!(file, file |> File.read!() |> String.replace(app.version, "0.9"))
      end

      assert :ok = Apps.update("firefox")
      assert_receive {:app_finished, "firefox", :update, :ok}, 5_000
      assert server(data_dir, "firefox") == expected
      assert Apps.login(hd(Apps.list_installed())).username == "mark"
    end

    test "are used again for data that was kept", %{data_dir: data_dir} do
      login = fn -> Apps.login(hd(Apps.list_installed())) end

      uninstall = fn opts ->
        :ok = Apps.uninstall("firefox", opts)
        assert_receive {:app_finished, "firefox", :uninstall, :ok}, 5_000
      end

      assert :ok = install("firefox", %{"CUSTOM_USER" => "mark", "PASSWORD" => "mine"})
      uninstall.([])
      assert Apps.kept_values?("firefox")
      kept = Path.join(data_dir, ".kept-firefox")
      assert Bitwise.band(File.stat!(kept).mode, 0o777) == 0o600

      assert :ok = install("firefox", %{"PASSWORD" => "other"})
      assert login.() == %{username: "mark", password: "other"}
      refute Apps.kept_values?("firefox")

      uninstall.(delete_data: true)
      refute Apps.kept_values?("firefox")
      assert :ok = install("firefox")
      assert %{username: "admin", password: <<_::binary-size(24)>>} = login.()

      # Nothing was chosen
      uninstall.([])
      refute Apps.kept_values?("firefox")
    end

    test "are refused when they can't be used", %{data_dir: data_dir} do
      for values <- [
            %{"PASSWORD" => "a\nAPP_BIND=0.0.0.0"},
            %{"PASSWORD" => "\"open"},
            %{"PUID" => "0"},
            %{"TZ" => "a b"},
            %{"APP_BIND" => "0.0.0.0"}
          ] do
        assert {:error, message} = install("firefox", values)
        assert is_binary(message)
      end

      refute File.exists?(Path.join(data_dir, "firefox"))
    end

    test "can be ones that aren't set by default", %{data_dir: data_dir} do
      assert :ok = install("code-server", %{"DEFAULT_WORKSPACE" => "/config/x"})
      environment = server(data_dir, "code-server")
      assert environment["DEFAULT_WORKSPACE"] == "${APP_ENV_DEFAULT_WORKSPACE}"
      assert environment["PASSWORD"] == "${APP_PASSWORD}"
      refute is_map_key(environment, "SUDO_PASSWORD")
      assert env(data_dir, "code-server") =~ "APP_ENV_DEFAULT_WORKSPACE=/config/x\n"
    end

    defp change_values(id, values) do
      with :ok <- Apps.change_values(id, values) do
        assert_receive {:app_finished, ^id, :configure, result}, 5_000
        result
      end
    end

    test "can be changed later, and go back to the default", %{data_dir: data_dir} do
      files = fn ->
        for file <- [".env", "docker-compose.yml"],
            do: File.read!(Path.join([data_dir, "firefox", file]))
      end

      values = fn -> Apps.values(hd(Apps.list_installed())) end
      assert :ok = install("firefox", %{})
      before = files.()
      assert values.() == %{}

      chosen = %{"CUSTOM_USER" => "mark", "PASSWORD" => "mine", "FIREFOX_CLI" => "--kiosk"}
      assert :ok = change_values("firefox", Map.put(chosen, "TZ", ""))
      assert values.() == chosen
      assert Apps.login(hd(Apps.list_installed())) == %{username: "mark", password: "mine"}
      assert server(data_dir, "firefox")["FIREFOX_CLI"] == "${APP_ENV_FIREFOX_CLI}"
      assert commands(data_dir, "firefox") =~ ~r/up --detach --remove-orphans\n\z/

      assert :ok = change_values("firefox", %{"PASSWORD" => "mine"})
      assert server(data_dir, "firefox")["CUSTOM_USER"] == "admin"
      refute is_map_key(server(data_dir, "firefox"), "FIREFOX_CLI")

      assert :ok = change_values("firefox", %{})
      assert values.() == %{}
      assert [env, compose] = files.()
      assert Enum.sort(String.split(env, "\n")) == Enum.sort(String.split(hd(before), "\n"))
      assert Jason.decode!(compose) == Jason.decode!(List.last(before))

      # Such as for a page that is still open while it is uninstalled
      [app] = Apps.list_installed()
      File.rm!(Path.join(data_dir, "firefox/docker-compose.yml"))
      assert Apps.values(app) == %{}
      File.write!(Path.join(data_dir, "firefox/docker-compose.yml"), compose)

      assert {:error, "TZ must be" <> _} = change_values("firefox", %{"TZ" => "a b"})
      assert {:error, :not_found} = change_values("gone", %{})
    end

    test "go back when the app stops right away", %{data_dir: data_dir} do
      assert :ok = install("firefox", %{"PASSWORD" => "mine"})
      path = Path.join(data_dir, "firefox")
      before = for file <- File.ls!(path), do: {file, File.read!(Path.join(path, file))}

      crashed =
        Homeyard.ContainersFixtures.listed_container(%{
          "State" => "restarting",
          "Status" => "Restarting (1) 1 second ago",
          "Labels" => %{
            "com.docker.compose.project" => "homeyard-firefox",
            "com.docker.compose.service" => "server"
          }
        })

      # Instead of the one without containers
      stop_supervised!(Task)
      Homeyard.FakeDocker.start(fn "GET", "/containers/json" <> _ -> {200, [crashed]} end)
      assert {:error, message} = change_values("firefox", %{"PASSWORD" => "other"})
      assert message =~ "server stopped right after it was started"
      assert message =~ "went back"
      assert before == for(file <- File.ls!(path), do: {file, File.read!(Path.join(path, file))})
    end

    test "leave out those that something else depends on" do
      {:ok, app} = App.read(Application.app_dir(:homeyard, "priv/catalog/miniflux"))
      entries = Homeyard.Apps.Environment.list(app)

      {managed, chosen} = Enum.split_with(entries, & &1.managed)

      assert [
               %{name: "ADMIN_PASSWORD", variable: "APP_PASSWORD", secret?: true},
               %{name: "ADMIN_USERNAME", variable: "APP_USERNAME", secret?: false}
             ] = chosen

      assert Enum.map(managed, & &1.name) ==
               ~w(CREATE_ADMIN DATABASE_URL POSTGRES_DB POSTGRES_PASSWORD POSTGRES_USER RUN_MIGRATIONS)

      assert Enum.find(managed, &(&1.name == "POSTGRES_USER")).managed =~ "the database"
      assert {:error, _} = Homeyard.Apps.Environment.variables(app, %{"DATABASE_URL" => "x"})

      # Only what was chosen is changed
      compose = App.compose(app)
      assert Homeyard.Apps.Environment.put(compose, app, %{"APP_PASSWORD" => "x"}) == compose
      before = YamlElixir.read_from_string!(compose)

      changed =
        compose
        |> Homeyard.Apps.Environment.put(app, %{"APP_USERNAME" => "mark"})
        |> YamlElixir.read_from_string!()

      path = ["services", "server", "environment", "ADMIN_USERNAME"]

      assert Map.delete(changed, "x-homeyard-environment") ==
               put_in(before, path, "${APP_USERNAME}")

      assert changed["x-homeyard-environment"] == %{"server" => %{"ADMIN_USERNAME" => "admin"}}
    end
  end

  test "refuses ids that aren't in the catalog" do
    assert {:error, :not_found} = Apps.install("../working")
    assert {:error, :not_found} = Apps.uninstall("working")
  end

  test "every app in the real catalog is valid" do
    paths = Path.wildcard(Application.app_dir(:homeyard, "priv/catalog/*"))
    assert paths != []

    for path <- paths do
      assert {:ok, %App{}} = App.read(path)
      assert File.exists?(Path.join(path, "docker-compose.yml"))
      {:ok, app} = App.read(path)
      assert app.screenshots != []
      for %{file: file} <- app.screenshots, do: assert(File.exists?(Path.join(path, file)))
    end
  end
end
