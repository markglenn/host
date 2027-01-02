defmodule Homeyard.Apps.ComposeFileTest do
  # The pretend Compose reads its answers from the folder of the apps
  use Homeyard.DataCase

  alias Homeyard.Apps
  alias Homeyard.Apps.ComposeFile
  alias Homeyard.FakeDocker

  @text "services: {web: {image: shop}}"

  # What Compose makes of a file with most of what matters
  @config %{
    "name" => "homeyard-my-shop",
    "services" => %{
      "db" => %{
        "image" => "postgres:18",
        "volumes" => [%{"type" => "volume", "source" => "data", "target" => "/data"}]
      },
      "web" => %{
        "image" => "registry.local:5000/shop:1.2@sha256:abc",
        "environment" => %{"PASS" => "a$$b"},
        "ports" => [
          %{"target" => 80, "published" => "41900", "protocol" => "tcp"},
          %{
            "target" => 81,
            "published" => "41901",
            "protocol" => "udp",
            "host_ip" => "127.0.0.1"
          }
        ],
        "volumes" => [
          %{"type" => "bind", "source" => "FOLDER/html", "target" => "/html", "read_only" => true}
        ]
      }
    },
    "volumes" => %{"data" => %{"name" => "homeyard-my-shop_data"}}
  }

  # An archive ends with two empty blocks
  @archive String.duplicate("data", 128) <> <<0::size(1024)-unit(8)>>

  setup do
    config = Application.fetch_env!(:homeyard, Apps)
    clean = fn -> Enum.each([:data_dir, :backups_dir], &File.rm_rf!(config[&1])) end
    clean.()
    on_exit(clean)
    File.mkdir_p!(config[:data_dir])

    taken = %{Id: "1", Names: ["/taken"], Image: "x", State: "running", Status: "", Ports: []}
    volumes = start_supervised!({Agent, fn -> [] end}, id: :volumes)

    containers =
      start_supervised!({Agent, fn -> [Map.put(taken, :Labels, %{})] end}, id: :containers)

    test = self()

    FakeDocker.start(fn
      "GET", "/containers/json" <> _ ->
        {200, containers |> Agent.get(& &1) |> Enum.map(&stopped/1)}

      "GET", "/volumes" <> _ ->
        {200, %{Volumes: Agent.get(volumes, & &1)}}

      "POST", "/volumes/create" ->
        {201, %{}}

      "POST", "/containers/create" <> _ ->
        {201, %{Id: "helper"}}

      "GET", "/containers/helper/archive" <> _ ->
        {200, {:raw, @archive}}

      "PUT", "/containers/helper/archive" <> _ ->
        {200, ""}

      "DELETE", path ->
        send(test, {:deleted, path})
        {204, ""}
    end)

    answer(@config, %{"PASS" => %{"DefaultValue" => "", "Required" => true}, "PATH" => %{}})
    %{dir: config[:data_dir], volumes: volumes, containers: containers}
  end

  # The app is stopped with Compose, which only the log of the pretend one shows
  defp stopped(%{Labels: %{"com.docker.compose.project" => "homeyard-" <> id}} = container) do
    case File.read(Path.join(dir(), id <> ".log")) do
      {:ok, log} ->
        last = Regex.scan(~r/ (up|start|stop|down)\b/, log) |> List.last()

        if last in [[" stop", "stop"], [" down", "down"]],
          do: %{container | State: "exited", Status: "Exited (0)"},
          else: container

      {:error, _reason} ->
        container
    end
  end

  defp stopped(container), do: container

  defp dir, do: Application.fetch_env!(:homeyard, Apps)[:data_dir]

  defp answer(config, variables \\ %{}) do
    File.write!(Path.join(dir(), "config.json"), Jason.encode!(config))
    File.write!(Path.join(dir(), "variables.json"), Jason.encode!(variables))
  end

  defp service(changes), do: put_in(@config, ["services", "web"], Map.merge(web(), changes))
  defp web, do: @config["services"]["web"]

  defp check(attrs \\ %{}) do
    Apps.check_compose(
      Map.merge(%{name: "My Shop", logo: "", text: @text, variables: %{"PASS" => "a$b"}}, attrs)
    )
  end

  test "shows what a file does" do
    assert {:ok, review, variables} = check()
    assert variables == [%{name: "PASS", default: "", required: true}]
    assert Enum.map(review.services, & &1.name) == ["db", "web"]

    assert [%{port: "41900", address: "127.0.0.1"}, %{port: "41901", protocol: "udp"}] =
             review.ports

    assert [%{key: "./html", read_only: true, kind: :own, chosen: nil}] = review.folders

    assert [%{key: "volume:data", name: "homeyard-my-shop_data", changeable: true}] =
             review.volumes

    assert review.warnings == []

    # Nothing is left of the check
    assert Enum.sort(File.ls!(dir())) |> Enum.reject(&(&1 =~ ~r/json|log/)) == []
  end

  test "installs it on the address for apps, with the original kept", %{dir: dir} do
    Apps.subscribe()
    attrs = %{name: "My Shop", logo: "https://shop.local/a.png", text: @text}
    assert {:ok, "my-shop"} = Apps.install_compose(Map.put(attrs, :variables, %{"PASS" => "a$b"}))
    assert_receive {:app_finished, "my-shop", :install, :ok}, 5_000

    assert [%{name: "My Shop", source: :compose, version: "1.2"}] = Apps.list_installed()
    path = Path.join(dir, "my-shop")
    assert File.read!(path <> "/compose.original.yml") == @text
    assert File.read!(path <> "/.env") == "APP_BIND=127.0.0.1\nPASS=a$b\n"

    compose = path |> Path.join("docker-compose.yml") |> File.read!() |> Jason.decode!()
    assert %{"db" => db, "web" => web} = compose["services"]
    assert [%{"host_ip" => "${APP_BIND}"}, %{"host_ip" => "127.0.0.1"}] = web["ports"]
    assert [%{"source" => "./html"}] = web["volumes"]
    assert web["labels"] == %{"homeyard.name" => "My Shop", "homeyard.logo" => attrs.logo}
    assert db["labels"]["homeyard.helper"] == "true"
    assert web["environment"] == %{"PASS" => "a$$b"}

    # It has passwords
    for file <- ["docker-compose.yml", "compose.original.yml", ".env"],
        do: assert(Bitwise.band(File.stat!(Path.join(path, file)).mode, 0o077) == 0)

    assert {:error, "There is already an app" <> _, _} = check()
  end

  test "can be backed up and restored after uninstalling" do
    Apps.subscribe()
    attrs = %{name: "My Shop", logo: "", text: @text, variables: %{"PASS" => "x"}}
    {:ok, id} = Apps.install_compose(attrs)
    assert_receive {:app_finished, ^id, :install, :ok}, 5_000
    :ok = Apps.backup(id)
    assert_receive {:app_finished, ^id, :backup, :ok}, 5_000
    assert Apps.list_backed_up() == []

    :ok = Apps.uninstall(id)
    assert_receive {:app_finished, ^id, :uninstall, :ok}, 5_000
    refute File.exists?(Path.join(dir(), id))
    assert [%{id: ^id, source: :compose}] = Apps.list_backed_up()

    [backup] = Apps.list_backups(id)
    :ok = Apps.restore(id, backup.id)
    assert_receive {:app_finished, ^id, :restore, :ok}, 5_000
    assert File.read!(Path.join(dir(), "#{id}/compose.original.yml")) == @text
    assert File.read!(Path.join(dir(), "#{id}/.env")) =~ "PASS=x"
  end

  test "warns about what gives an app control" do
    home = System.user_home!()

    for {changes, warning} <- [
          {%{"privileged" => true}, "full control"},
          {%{"network_mode" => "host"}, "network of this machine directly"},
          {%{"pid" => "host"}, "isn't separated"},
          {%{"cap_add" => ["CAP_SYS_ADMIN"]}, "change the system"},
          {%{"devices" => [%{"source" => "/dev/sda"}]}, "/dev/sda"},
          {%{"security_opt" => ["seccomp:unconfined"]}, "protection of Docker"},
          {%{"volumes" => [bind("/var/run/docker.sock")]}, "control Docker"},
          {%{"volumes" => [bind("/var/run")]}, "control Docker"},
          {%{"volumes" => [bind("/")]}, "read and change /,"},
          {%{"volumes" => [bind("/etc/ssl")]}, "/etc/ssl"},
          {%{"volumes" => [bind("/mnt/../etc")]}, "/etc"},
          {%{"volumes" => [bind(home <> "/.ssh")]}, ".ssh"},
          {%{"ports" => [port(%{"host_ip" => "0.0.0.0"})]}, "whole network"}
        ] do
      answer(service(changes))
      assert {:ok, review, _variables} = check()
      assert Enum.any?(review.warnings, &(&1 =~ warning)), "no warning for #{inspect(changes)}"
    end

    answer(
      Map.put(@config, "volumes", %{
        "a" => %{"name" => "a", "external" => true},
        "b" => %{"name" => "b", "driver_opts" => %{"o" => "bind", "device" => "/etc"}}
      })
    )

    assert {:ok, %{warnings: ["It uses the volume a of" <> _, "The volume b is /etc" <> _]}, _} =
             check()

    answer(service(%{"volumes" => [bind("/etc/localtime"), bind("/mnt/music")]}))
    assert {:ok, %{warnings: []}, _variables} = check()
  end

  defp bind(source), do: %{"type" => "bind", "source" => source, "target" => "/x"}

  defp port(changes),
    do: Map.merge(%{"target" => 80, "published" => "41900", "protocol" => "tcp"}, changes)

  test "refuses files that need something else before Compose reads them", %{dir: dir} do
    for {text, message} <- [
          {"", "Paste"},
          {"hello", "isn't a Compose file"},
          {"services: [", "can't be read"},
          {"include: [/etc/x.yml]\n" <> @text, "includes other files"},
          {"services: {a: {build: .}}", "builds its own image"},
          {"x-a: &a\n  build: .\nservices:\n  a:\n    <<: *a\n    image: x",
           "builds its own image"},
          {"x-a: &a {env_file: /etc/x}\nservices: {a: {<<: *a, image: x}}",
           "on lines of its own"},
          {"services: {a: {extends: {file: /etc/x, service: b}}}", "extends another file"},
          {"services: {a: {image: x, env_file: /etc/shadow}}", "variables from a file"},
          {"services: {a: {image: x, env_file: [{path: web.env}]}}", "variables from a file"},
          {"secrets: {key: {file: ./key}}\n" <> @text, "needs other files, for key"}
        ] do
      assert {:error, error, []} = check(%{text: text})
      assert error =~ message
    end

    assert Path.wildcard(Path.join(dir, "*.log")) == []
    assert {:ok, _, _} = check(%{text: "services: {a: {image: x, env_file: .env}}"})
  end

  test "refuses what would be in the way of something else", %{volumes: volumes, dir: dir} do
    answer(service(%{"container_name" => "taken"}))
    assert {:error, "There is already a container named taken", _} = check()

    answer(@config)
    {:ok, socket} = :gen_tcp.listen(41_900, ip: {127, 0, 0, 1})
    # Another one can be picked, so the rest is still shown
    assert {:ok, %{ports: [%{problem: "Port 41900 is already in use" <> _}, _]}, _} = check()

    attrs = %{name: "My Shop", logo: "", text: @text, variables: %{}}
    assert {:error, "Port 41900 is already in use" <> _} = Apps.install_compose(attrs)

    ports = %{"web/80/tcp" => "41905"}
    assert {:ok, %{ports: [%{port: "41905", problem: nil}, _]}, _} = check(%{ports: ports})
    :gen_tcp.close(socket)

    volume = fn project ->
      %{"Name" => "homeyard-my-shop_data", "Labels" => %{"com.docker.compose.project" => project}}
    end

    Agent.update(volumes, fn _ -> [volume.("other")] end)
    assert {:error, "The volume homeyard-my-shop_data is already there" <> _, _} = check()
    # Its own, from before it was uninstalled
    Agent.update(volumes, fn _ -> [volume.("homeyard-my-shop")] end)
    assert {:ok, _, _} = check()

    answer(service(%{"volumes" => [bind(Path.join(dir, "other/data"))]}))
    assert {:error, "web uses a folder outside its own" <> _, _} = check()

    assert {:error, "The store has an app" <> _, _} = check(%{name: "Working"})
    assert {:error, "Use another name", _} = check(%{name: "New"})
    assert {:error, "Give the app a name", _} = check(%{name: " "})
    assert {:error, "The address of the icon" <> _, _} = check(%{logo: "javascript:x"})
    assert {:error, "PASS can only" <> _, _} = check(%{variables: %{"PASS" => "a\nB=c"}})
  end

  test "shows what Compose has against it, and the variables", %{dir: dir} do
    File.write!(Path.join(dir, "config.error"), """
    time="now" level=warning msg="The TAG variable is not set"
    required variable PASS is missing a value
    """)

    assert {:error, "required variable PASS is missing a value", [%{name: "PASS"}]} = check()
  end

  test "uses other folders that were picked", %{dir: dir, volumes: volumes} do
    # Not in the system's temporary folder, as that is behind a link on macOS
    root = Path.expand("tmp/test_picked-#{System.unique_integer([:positive])}")
    # A name that Compose would see as a variable
    disk = Path.join(root, "big $disk")
    File.mkdir_p!(disk)
    config = Application.get_env(:homeyard, Homeyard.Folders, [])
    Application.put_env(:homeyard, Homeyard.Folders, Keyword.put(config, :roots, [root]))

    on_exit(fn ->
      Application.put_env(:homeyard, Homeyard.Folders, config)
      File.rm_rf!(root)
    end)

    answer(
      service(%{
        "volumes" => [
          bind("FOLDER/html"),
          Map.put(bind("/path/to/media"), "read_only", true),
          bind("/etc/localtime"),
          %{"type" => "volume", "source" => "data", "target" => "/shared", "volume" => %{}}
        ]
      })
    )

    assert {:ok, review, _} = check()

    assert [
             %{key: "./html", changeable: true, missing: false},
             %{key: "/etc/localtime", changeable: false},
             %{key: "/path/to/media", changeable: true, missing: true, kind: :folder}
           ] = review.folders

    # It isn't used, so it isn't in the way either
    Agent.update(volumes, fn _ -> [%{"Name" => "homeyard-my-shop_data", "Labels" => %{}}] end)
    assert {:error, "The volume" <> _, _} = check()

    folders = %{
      "/path/to/media" => disk,
      "volume:data" => disk,
      # These can't be changed, or aren't in the file
      "/etc/localtime" => disk,
      "/gone" => disk
    }

    Apps.subscribe()
    attrs = %{name: "My Shop", logo: "", text: @text, variables: %{}, folders: folders}
    assert {:ok, id} = Apps.install_compose(attrs)
    assert_receive {:app_finished, ^id, :install, :ok}, 5_000

    assert [%{chosen_folders: chosen}] = Apps.list_installed()
    assert Map.keys(chosen) == ["/path/to/media", "volume:data"]
    assert File.read!(Path.join(dir, "#{id}/compose.original.yml")) == @text

    compose = dir |> Path.join("#{id}/docker-compose.yml") |> File.read!() |> Jason.decode!()
    source = String.replace(disk, "$", "$$")
    picked = %{"type" => "bind", "source" => source, "bind" => %{"create_host_path" => false}}

    assert compose["services"]["web"]["volumes"] == [
             bind("./html"),
             Map.merge(picked, %{"target" => "/x", "read_only" => true}),
             bind("/etc/localtime"),
             Map.put(picked, "target", "/shared")
           ]

    assert compose["services"]["db"]["volumes"] == [Map.put(picked, "target", "/data")]
    assert compose["volumes"] == %{}

    for path <- ["/etc", root, "/nowhere"] do
      attrs = %{name: "Other", folders: %{"./html" => path}, variables: %{}}
      Agent.update(volumes, fn _ -> [] end)
      assert {:error, message, _} = check(attrs)
      refute message =~ "volume"
    end
  end

  test "uses other ports that were picked" do
    answer(
      service(%{"ports" => [port(%{}), port(%{"published" => "41910"}), port(%{"target" => 9})]})
    )

    ports = %{
      "web/80/tcp" => " 41920 ",
      "web/80/tcp/2" => "70000",
      "web/9/tcp" => "41920",
      "x" => "1"
    }

    assert {:ok, review, _} = check(%{ports: ports})

    assert [
             %{key: "web/80/tcp", port: "41920", original: "41900", problem: nil},
             %{key: "web/80/tcp/2", problem: "Use a number" <> _},
             %{key: "web/9/tcp", problem: "This is already used" <> _}
           ] = review.ports

    assert [%{"published" => "41920", "host_ip" => "${APP_BIND}"} | _] =
             Jason.decode!(review.compose)["services"]["web"]["ports"]
  end

  describe "editing" do
    setup %{dir: dir} do
      Apps.subscribe()
      attrs = %{name: "My Shop", logo: "", text: @text, variables: %{"PASS" => "x"}}
      {:ok, id} = Apps.install_compose(attrs)
      assert_receive {:app_finished, ^id, :install, :ok}, 5_000
      %{id: id, path: Path.join(dir, id)}
    end

    defp files(path),
      do: for(file <- File.ls!(path), into: %{}, do: {file, File.read!(Path.join(path, file))})

    defp edit(id, changes, opts \\ []) do
      attrs = %{id: id, name: "Shop 2", logo: "", text: @text <> " ", variables: %{"PASS" => "y"}}
      assert :ok = Apps.edit_compose(Map.merge(attrs, changes), opts)
      assert_receive {:app_finished, ^id, :edit, result}, 5_000
      result
    end

    test "changes the file, variables and ports", %{id: id, path: path} do
      # The setting for new apps isn't for this one
      Apps.put_access("0.0.0.0")
      answer(service(%{"image" => "shop:3"}))
      assert :ok = edit(id, %{ports: %{"web/80/tcp" => "41930"}})

      assert {:ok, app, @text <> " ", %{"PASS" => "y"}} = Apps.compose_source(id)
      assert %{name: "Shop 2", version: "3", chosen_ports: %{"web/80/tcp" => "41930"}} = app
      assert files(path)[".env"] == "APP_BIND=127.0.0.1\nPASS=y\n"
      assert files(path)["docker-compose.yml"] =~ ~s("published": "41930")
      assert File.read!(path <> ".log") =~ "up --detach --remove-orphans"
    end

    test "goes back when the app can't start", %{id: id, path: path, dir: dir} do
      before = files(path)

      answer(service(%{"image" => "unmountable"}))
      assert {:error, message} = edit(id, %{})
      assert message =~ "invalid mount config"
      assert message =~ "went back"
      assert files(path) == before

      # Nothing was replaced yet, so nothing has to start again
      File.write!(Path.join(dir, "unavailable"), "")
      File.rm!(path <> ".log")
      assert {:error, "manifest unknown"} = edit(id, %{})
      assert files(path) == before
      refute File.exists?(path <> ".log")
      assert Apps.list_backups(id) == []
    end

    test "backs up the data, and goes back to it", context do
      %{id: id, path: path, containers: containers, volumes: volumes} = context
      labels = %{"com.docker.compose.project" => "homeyard-my-shop"}
      volume = %{"Name" => "homeyard-my-shop_data", "Driver" => "local", "Labels" => labels}
      Agent.update(volumes, fn _ -> [volume] end)

      running(containers, id, "running", "Up 1 second")
      assert :ok = edit(id, %{})
      assert [%{kind: :edit, volumes: [_]} = backup] = Apps.list_backups(id)
      assert File.read!(path <> ".log") =~ ~r/ stop .* up --detach/s
      refute_received {:docker_upload, _, _}

      before = files(path)
      running(containers, id, "restarting", "Restarting (1) 1 second ago")
      assert {:error, message} = edit(id, %{name: "Shop 3"})
      assert message =~ "went back to how the app was before"
      refute message =~ "except"
      assert files(path) == before
      assert_received {:docker_upload, _, body}
      assert :zlib.gunzip(body) == @archive

      # The one that was used is gone, the other is of the edit that worked
      assert Apps.list_backups(id) == [backup]
      assert Apps.Backup.list_interrupted() == []
    end

    test "can skip the backup", %{id: id, path: path, containers: containers} do
      before = files(path)
      running(containers, id, "restarting", "Restarting (1) 1 second ago")
      assert {:error, message} = edit(id, %{}, backup: false)
      assert message =~ "except for its data"
      assert files(path) == before
      assert Apps.list_backups(id) == []
      refute File.read!(path <> ".log") =~ " stop "
    end

    test "goes back when a container stops right away", %{
      id: id,
      path: path,
      containers: containers
    } do
      before = files(path)

      running(containers, id, "running", "Up 1 second")
      assert :ok = edit(id, %{name: "My Shop", text: @text, variables: %{"PASS" => "x"}})
      assert files(path) == before

      running(containers, id, "restarting", "Restarting (1) 1 second ago")
      assert {:error, "web stopped right after" <> _} = edit(id, %{})
      assert files(path) == before
    end

    test "can keep its own port, but not take another one", %{id: id, containers: containers} do
      {:ok, socket} = :gen_tcp.listen(41_900, ip: {127, 0, 0, 1})
      attrs = %{id: id}
      assert {:ok, %{ports: [%{problem: "Port 41900" <> _}, _]}, _} = check(attrs)

      # Now it is this app that has it
      running(containers, id, "running", "Up", [
        %{PublicPort: 41_900, PrivatePort: 80, Type: "tcp"}
      ])

      assert {:ok, %{ports: [%{problem: nil}, _]}, _} = check(attrs)
      :gen_tcp.close(socket)

      assert {:error, "This app isn't installed" <> _, _} = check(%{id: "gone"})
      assert {:error, :not_found} = Apps.compose_source("gone")
      assert {:error, :not_found} = Apps.change_port(id, "41950")
    end

    defp running(containers, id, state, status, ports \\ []) do
      labels = %{
        "com.docker.compose.project" => "homeyard-" <> id,
        "com.docker.compose.service" => "web"
      }

      container = %{
        Id: "2",
        Names: ["/web"],
        Image: "x",
        State: state,
        Status: status,
        Ports: ports,
        Labels: labels
      }

      Agent.update(containers, fn _ -> [container] end)
    end
  end

  test "deletes volumes that aren't in the file anymore", %{volumes: volumes, dir: dir} do
    Apps.subscribe()
    {:ok, id} = Apps.install_compose(%{name: "My Shop", logo: "", text: @text, variables: %{}})
    assert_receive {:app_finished, ^id, :install, :ok}, 5_000
    Agent.update(volumes, fn _ -> [%{"Name" => "homeyard-my-shop_old", "Labels" => %{}}] end)
    :ok = Apps.uninstall(id, delete_data: true)
    assert_receive {:app_finished, ^id, :uninstall, :ok}, 5_000
    assert_received {:deleted, "/volumes/homeyard-my-shop_old"}
    refute File.exists?(Path.join(dir, id))
  end

  test "refuses files that are missing next to it" do
    mount = %{"type" => "bind", "source" => "FOLDER/nginx.conf", "target" => "/etc/nginx.conf"}
    answer(service(%{"volumes" => [mount]}))
    assert {:error, "web needs the file ./nginx.conf" <> _, _} = check()

    mount = %{mount | "source" => "FOLDER/.env", "target" => "/app/config.txt"}
    answer(service(%{"volumes" => [mount]}))
    assert {:ok, _, _} = check()
  end

  test "writes variables so that they are read the same" do
    variables = %{"A" => "", "B" => "it's \"$x\" \\ #y", "C" => "a b # c", "D" => "$HOME"}

    assert variables |> ComposeFile.format_variables() |> ComposeFile.parse_variables() ==
             variables
  end

  test "reads an .env file" do
    assert ComposeFile.parse_variables("""
           # comment
           A=1
           export B = two words # why
           C='a # b $c'
           D="say \\"hi\\"" # x
           E=
           F=a#b
           not a variable
           """) == %{
             "A" => "1",
             "B" => "two words",
             "C" => "a # b $c",
             "D" => ~s(say "hi"),
             "E" => "",
             "F" => "a#b"
           }
  end
end
