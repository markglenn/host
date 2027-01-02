defmodule Homeyard.Apps.BackupTest do
  # The apps and their backups are in the same folder for every test
  use Homeyard.DataCase

  alias Homeyard.Apps
  alias Homeyard.Apps.Backup
  alias Homeyard.FakeDocker

  @volume %{
    "Name" => "homeyard-working_data",
    "Driver" => "local",
    "Options" => nil,
    "Labels" => %{
      "com.docker.compose.project" => "homeyard-working",
      "com.docker.compose.volume" => "data"
    }
  }

  # An archive ends with two empty blocks
  @archive String.duplicate("data", 128) <> <<0::size(1024)-unit(8)>>

  setup do
    config = Application.fetch_env!(:homeyard, Apps)
    clean = fn -> Enum.each([:data_dir, :backups_dir], &File.rm_rf!(config[&1])) end
    clean.()
    on_exit(clean)

    # What the pretend Docker has. The tests change it to let something fail.
    docker =
      start_supervised!(
        {Agent,
         fn ->
           %{state: "running", volumes: [@volume], archive: @archive, upload: 200, status: ""}
         end}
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
    log = Path.join(Application.fetch_env!(:homeyard, Apps)[:data_dir], "working.log")
    commands = log |> File.read!() |> String.split("\n", trim: true)

    last =
      Enum.find(Enum.reverse(commands), &(&1 =~ ~r/ (up|start|stop|down)\b/))

    stopped? = last =~ ~r/ (stop|down)\b/

    state =
      if state[:crash] && !stopped? && not (File.read!(state.crash) =~ "# old"),
        do: %{state | state: "restarting", status: "Restarting (1) 1 second ago"},
        else: state

    %{
      Id: "1",
      Names: ["/homeyard-working-server-1"],
      Image: "working",
      State: if(stopped?, do: "exited", else: state.state),
      Status: state.status,
      Ports: [],
      Labels: %{
        "com.docker.compose.project" => "homeyard-working",
        "com.docker.compose.service" => "server"
      }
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

    file = Path.join(backup.path, "volumes/homeyard-working_data.tar.gz")
    assert file |> File.read!() |> :zlib.gunzip() == @archive
    assert volume["size"] == File.stat!(file).size
    assert File.read!(Path.join(Backup.files_path(backup), ".env")) == File.read!(app <> "/.env")

    # It has the passwords
    for path <- [dir, backup.path, file],
        do: assert(Bitwise.band(File.stat!(path).mode, 0o077) == 0)

    assert_received {:docker, "DELETE", "/containers/homeyard-backup-working" <> _}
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
    File.write!(Path.join(backup.path, "volumes/homeyard-working_data.tar.gz"), "x", [:append])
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

  test "continues after Homeyard was stopped", %{app: app, dir: dir} do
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

  describe "updating" do
    setup %{app: app} do
      manifest = app <> "/app.yml"
      File.write!(manifest, manifest |> File.read!() |> String.replace("1.0", "0.9"))
      # Something that only the old version has
      File.write!(app <> "/docker-compose.yml", "\n# old\n", [:append])
      clear_commands(app)
      uploads()
      :ok
    end

    defp update do
      assert :ok = Apps.update("working")
      assert_receive {:app_finished, "working", :update, result}, 5_000
      result
    end

    defp version, do: hd(Apps.list_installed()).version

    test "makes a backup of the old version first", %{app: app} do
      assert :ok = update()
      assert version() == "1.0"
      assert [_, "stop --timeout 60", "up --detach --remove-orphans"] = commands(app)

      assert [%{kind: :update, version: "0.9"} = backup] = Apps.list_backups("working")
      assert File.read!(Backup.files_path(backup) <> "/docker-compose.yml") =~ "# old"
      refute File.read!(app <> "/docker-compose.yml") =~ "# old"
      assert Backup.list_interrupted() == []
      assert uploads() == []
    end

    test "doesn't happen when the backup fails", %{app: app, docker: docker} do
      put_docker(docker, %{archive: "incomplete"})
      assert {:error, "Docker couldn't read all data" <> _} = update()
      assert version() == "0.9"
      assert File.read!(app <> "/docker-compose.yml") =~ "# old"
      assert [_, "stop --timeout 60", "start"] = commands(app)
      assert Apps.list_backups("working") == []
    end

    test "goes back, with the data, when the new version crashes", context do
      %{app: app, docker: docker} = context
      crash_after_update(docker, app)
      assert {:error, message} = update()
      assert message =~ "stopped right after it was started"
      assert message =~ "went back"

      assert version() == "0.9"
      assert File.read!(app <> "/docker-compose.yml") =~ "# old"
      assert uploads() == [@archive]
      assert List.last(commands(app)) == "up --detach --remove-orphans"
      assert Apps.list_backups("working") == []
      assert Backup.list_interrupted() == []
    end

    test "can skip the backup", %{app: app, docker: docker} do
      crash_after_update(docker, app)
      assert :ok = Apps.update("working", backup: false)
      assert_receive {:app_finished, "working", :update, {:error, message}}, 5_000
      assert message =~ "except for its data"
      assert version() == "0.9"
      assert uploads() == []

      put_docker(docker, %{crash: nil})
      assert :ok = Apps.update("working", backup: false)
      assert_receive {:app_finished, "working", :update, :ok}, 5_000
      assert version() == "1.0"
      assert Apps.list_backups("working") == []
      refute "stop --timeout 60" in commands(app)
    end

    test "keeps the backup when going back fails", %{app: app, docker: docker} do
      crash_after_update(docker, app)
      put_docker(docker, %{upload: 500})
      assert {:error, message} = update()
      assert message =~ "Going back also failed: no space left"
      assert version() == "0.9"
      assert [%{kind: :update} = backup] = Apps.list_backups("working")

      # It can be restored from the app's page
      put_docker(docker, %{crash: nil})
      assert :ok = restore(backup)
      assert version() == "0.9"
    end

    test "leaves a stopped app stopped", %{app: app, docker: docker} do
      put_docker(docker, %{state: "exited"})
      assert :ok = update()
      assert version() == "1.0"
      assert [_, "up --no-start --remove-orphans"] = commands(app)
      assert [%{kind: :update}] = Apps.list_backups("working")
    end

    test "goes back after Homeyard was stopped halfway", %{app: app} do
      assert :ok = update()
      [backup] = Apps.list_backups("working")
      Backup.put_restoring("working", %{backup: backup.id, safety: nil, running: true})
      Apps.resume_interrupted()
      assert_receive {:app_finished, "working", :restore, :ok}, 5_000
      assert version() == "0.9"
      assert File.read!(app <> "/docker-compose.yml") =~ "# old"
      assert uploads() == [@archive]
    end

    test "keeps the last three backups, and all of the user", %{app: app} do
      assert :ok = backup()
      [manual] = Apps.list_backups("working")

      for _ <- 1..4 do
        manifest = app <> "/app.yml"
        File.write!(manifest, manifest |> File.read!() |> String.replace("1.0", "0.9"))
        assert :ok = update()
      end

      assert [%{kind: :update}, %{kind: :update}, %{kind: :update}, ^manual] =
               Apps.list_backups("working")
    end

    # Only the new version does, which doesn't have the comment
    defp crash_after_update(docker, app),
      do: put_docker(docker, %{crash: app <> "/docker-compose.yml"})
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
