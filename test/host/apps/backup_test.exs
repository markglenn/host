defmodule Host.Apps.BackupTest do
  # The apps and their backups are in the same folder for every test
  use Host.DataCase

  alias Host.Apps
  alias Host.Apps.Backup
  alias Host.FakeDocker

  @volume %{
    "Name" => "host-working_data",
    "Driver" => "local",
    "Options" => nil,
    "Labels" => %{
      "com.docker.compose.project" => "host-working",
      "com.docker.compose.volume" => "data"
    }
  }

  # An archive ends with two empty blocks
  @archive String.duplicate("data", 128) <> <<0::size(1024)-unit(8)>>

  setup do
    config = Application.fetch_env!(:host, Apps)
    clean = fn -> Enum.each([:data_dir, :backups_dir], &File.rm_rf!(config[&1])) end
    clean.()
    on_exit(clean)

    # What the pretend Docker has. The tests change it to let something fail.
    docker =
      start_supervised!(
        {Agent, fn -> %{state: "running", volumes: [@volume], archive: @archive, upload: 200} end}
      )

    FakeDocker.start(&respond(docker, &1, &2))
    Apps.subscribe()
    :ok = Apps.install("working")
    assert_receive {:app_finished, "working", :install, :ok}, 5_000

    %{docker: docker, app: Path.join(config[:data_dir], "working"), dir: config[:backups_dir]}
  end

  defp respond(docker, method, path) do
    state = Agent.get(docker, & &1)

    case {method, path} do
      {"GET", "/containers/json" <> _} ->
        # Stopping it is done with Compose, so after a stop it is seen as stopped
        {200, [container(state)]}

      {"GET", "/volumes?" <> _} ->
        {200, %{Volumes: state.volumes}}

      {"POST", "/volumes/create"} ->
        Agent.update(docker, &%{&1 | volumes: [@volume]})
        {201, %{}}

      {"DELETE", "/volumes/" <> _} ->
        Agent.update(docker, &%{&1 | volumes: []})
        {204, ""}

      {"POST", "/containers/create" <> _} ->
        {201, %{Id: "helper"}}

      {"DELETE", "/containers/" <> _} ->
        {204, ""}

      {"GET", "/containers/helper/archive" <> _} ->
        {200, {:raw, state.archive}}

      {"PUT", "/containers/helper/archive" <> _} ->
        # Only the first one fails
        Agent.update(docker, &%{&1 | upload: 200})
        {state.upload, if(state.upload == 200, do: "", else: %{message: "no space left"})}
    end
  end

  defp container(state) do
    log = Path.join(Application.fetch_env!(:host, Apps)[:data_dir], "working.log")
    commands = log |> File.read!() |> String.split("\n", trim: true)

    last =
      Enum.find(Enum.reverse(commands), &(&1 =~ ~r/ (up|start|stop|down)\b/))

    stopped? = last =~ ~r/ (stop|down)\b/

    %{
      Id: "1",
      Names: ["/host-working-server-1"],
      Image: "working",
      State: if(stopped?, do: "exited", else: state.state),
      Status: "",
      Ports: [],
      Labels: %{"com.docker.compose.project" => "host-working"}
    }
  end

  defp put_docker(docker, changes), do: Agent.update(docker, &Map.merge(&1, changes))

  defp commands(app) do
    for line <- (app <> ".log") |> File.read!() |> String.split("\n", trim: true),
        do: line |> String.split("docker-compose.yml ") |> List.last()
  end

  defp clear_commands(app) do
    # The last one tells the pretend Docker whether the app runs
    log = app <> ".log"
    last = log |> File.read!() |> String.split("\n", trim: true) |> List.last()
    File.write!(log, last <> "\n")
  end

  defp backup do
    assert :ok = Apps.backup("working")
    assert_receive {:app_finished, "working", :backup, result}, 5_000
    result
  end

  defp restore(backup) do
    assert :ok = Apps.restore("working", backup.id)
    assert_receive {:app_finished, "working", :restore, result}, 5_000
    result
  end

  defp uploads do
    receive do
      {:docker_upload, _path, body} -> [:zlib.gunzip(body) | uploads()]
    after
      0 -> []
    end
  end

  test "backs up the volumes and files while the app is stopped", %{app: app, dir: dir} do
    clear_commands(app)
    assert :ok = backup()
    assert [_up, "stop --timeout 60", "start"] = commands(app)

    assert [%Backup{version: "1.0", kind: :manual, volumes: [volume]} = backup] =
             Apps.list_backups("working")

    file = Path.join(backup.path, "volumes/host-working_data.tar.gz")
    assert file |> File.read!() |> :zlib.gunzip() == @archive
    assert volume["size"] == File.stat!(file).size
    assert File.read!(Path.join(Backup.files_path(backup), ".env")) == File.read!(app <> "/.env")

    # It has the passwords
    for path <- [dir, backup.path, file],
        do: assert(Bitwise.band(File.stat!(path).mode, 0o077) == 0)

    assert_received {:docker, "DELETE", "/containers/host-backup-working" <> _}
  end

  test "leaves a stopped app stopped", %{app: app, docker: docker} do
    put_docker(docker, %{state: "exited"})
    clear_commands(app)
    assert :ok = backup()
    assert [_up] = commands(app)
  end

  test "doesn't keep a backup that is incomplete", %{app: app, docker: docker, dir: dir} do
    # Docker adds its error to the archive when it can't read something
    put_docker(docker, %{archive: @archive <> ~s({"message":"oops"})})
    assert {:error, "Docker couldn't read all data" <> _} = backup()
    assert List.last(commands(app)) == "start"
    assert Apps.list_backups("working") == []
    assert File.ls!(Path.join(dir, "working")) == []
  end

  test "goes back to a backup, on the current port and folders", %{app: app, docker: docker} do
    assert :ok = backup()
    [backup] = Apps.list_backups("working")

    env = File.read!(app <> "/.env")
    port = Regex.run(~r/APP_PORT=\d+/, env) |> hd()

    File.write!(
      app <> "/.env",
      env
      |> String.replace(port, "APP_PORT=45000")
      |> String.replace(~r/APP_PASSWORD=.*/, "APP_PASSWORD=new")
    )

    put_docker(docker, %{
      archive: String.duplicate("newer data!!", 128) <> <<0::size(1024)-unit(8)>>
    })

    clear_commands(app)
    uploads()

    assert :ok = restore(backup)

    assert [_, "stop --timeout 60", "down --remove-orphans", "up --detach --remove-orphans"] =
             commands(app)

    assert uploads() == [@archive]
    assert File.read!(app <> "/.env") == String.replace(env, port, "APP_PORT=45000")

    # What was replaced can be restored too, and replaces an older one of those
    assert [%{kind: :restore} = first, ^backup] = Apps.list_backups("working")
    assert :ok = restore(backup)
    assert [%{kind: :restore} = second, ^backup] = Apps.list_backups("working")
    assert first.id != second.id
  end

  test "goes back when restoring fails", %{app: app, docker: docker, dir: dir} do
    assert :ok = backup()
    [backup] = Apps.list_backups("working")
    current = String.duplicate("current data", 128) <> <<0::size(1024)-unit(8)>>
    put_docker(docker, %{archive: current, upload: 500})
    uploads()

    assert {:error, "no space left. Everything was put back as it was"} = restore(backup)
    assert uploads() == [@archive, current]
    assert List.last(commands(app)) == "up --detach --remove-orphans"
    assert Apps.list_backups("working") == [backup]
    refute File.exists?(Path.join(dir, "working/restoring.json"))
  end

  test "doesn't touch the app for a damaged backup", %{app: app} do
    assert :ok = backup()
    [backup] = Apps.list_backups("working")
    File.write!(Path.join(backup.path, "volumes/host-working_data.tar.gz"), "x", [:append])
    clear_commands(app)

    assert {:error, "This backup is damaged" <> _} = restore(backup)
    assert [_start] = commands(app)
    refute_received {:docker, "DELETE", "/volumes/" <> _}
  end

  test "installs an app again, unless that would replace its data", context do
    %{app: app, docker: docker} = context
    assert :ok = backup()
    [backup] = Apps.list_backups("working")
    login = Apps.login(hd(Apps.list_installed()))

    :ok = Apps.uninstall("working")
    assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000
    assert {:error, "The data from before it was uninstalled" <> _} = restore(backup)
    refute_received {:docker, "DELETE", "/volumes/" <> _}
    assert Apps.list_installed() == []

    put_docker(docker, %{volumes: []})
    assert :ok = restore(backup)
    assert [installed] = Apps.list_installed()
    assert Apps.login(installed) == login
    assert Bitwise.band(File.stat!(app <> "/.env").mode, 0o777) == 0o600
  end

  test "continues after Host was stopped", %{app: app, dir: dir} do
    assert :ok = backup()
    [backup] = Apps.list_backups("working")

    # While it made a backup
    partial = Path.join(dir, "working/20200101T000000Z.partial")
    File.mkdir_p!(partial)
    File.write!(Path.join(partial, "running"), "")
    assert Apps.list_backups("working") == [backup]
    clear_commands(app)
    Apps.resume_interrupted()
    assert_receive {:app_finished, "working", :backup, :ok}, 5_000
    assert [_, "start"] = commands(app)
    refute File.exists?(partial)

    # While it restored one
    uploads()
    Backup.put_restoring("working", %{backup: backup.id, safety: nil, running: true})
    Apps.resume_interrupted()
    assert_receive {:app_finished, "working", :restore, :ok}, 5_000
    assert uploads() == [@archive]
    assert Backup.list_interrupted() == []
  end

  test "deletes a backup" do
    assert :ok = backup()
    [backup] = Apps.list_backups("working")
    assert {:error, :not_found} = Apps.delete_backup("working", "../working")
    assert :ok = Apps.delete_backup("working", backup.id)
    assert Apps.list_backups("working") == []
  end

  describe "data in the app's own folder" do
    setup %{app: app} do
      File.mkdir_p!(app <> "/data")
      File.write!(app <> "/data/notes.db", "notes")
      :ok
    end

    test "is backed up and restored", %{app: app} do
      assert :ok = backup()
      [%{folder: %{"size" => size}} = backup] = Apps.list_backups("working")
      assert size > 0
      assert File.read!(backup.path <> "/folder.tar.gz") |> :zlib.gunzip() == @archive
      assert Backup.size(backup) == size + hd(backup.volumes)["size"]

      # The pretend Docker doesn't extract it, but what was there is gone
      File.write!(app <> "/data/newer.db", "newer")
      uploads()
      assert :ok = restore(backup)
      assert uploads() == [@archive, @archive]
      assert Enum.sort(File.ls!(app)) == [".env", "app.yml", "docker-compose.yml"]
      assert [_, _] = Apps.list_backups("working")
      refute File.exists?(Path.join(Path.dirname(app), ".old-working"))

      # Damage to it is noticed as well
      File.write!(backup.path <> "/folder.tar.gz", "x", [:append])
      assert {:error, "This backup is damaged" <> _} = restore(backup)
    end

    test "is only deleted when asked to", %{app: app} do
      :ok = Apps.uninstall("working")
      assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000
      assert File.ls!(app) == ["data"]
      assert Apps.list_installed() == []

      # It is used again, like a volume
      :ok = Apps.install("working")
      assert_receive {:app_finished, "working", :install, :ok}, 5_000
      assert File.read!(app <> "/data/notes.db") == "notes"

      :ok = Apps.uninstall("working", delete_data: true)
      assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000
      refute File.exists?(app)
    end

    test "isn't replaced after uninstalling", %{app: app, docker: docker} do
      assert :ok = backup()
      [backup] = Apps.list_backups("working")
      :ok = Apps.uninstall("working")
      assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000

      put_docker(docker, %{volumes: []})
      assert {:error, "The data from before it was uninstalled" <> _} = restore(backup)
      assert File.read!(app <> "/data/notes.db") == "notes"
    end

    test "can be deleted when it belongs to another user", %{app: app} do
      File.chmod!(app <> "/data", 0o000)
      :ok = Apps.uninstall("working", delete_data: true)
      assert_receive {:app_finished, "working", :uninstall, :ok}, 5_000
      refute File.exists?(app)
      assert List.last(commands(app)) =~ "find /folder -xdev"
    end
  end
end
