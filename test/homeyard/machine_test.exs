defmodule Homeyard.MachineTest do
  # Not async, as Homeyard is made to run in a container
  use Homeyard.DataCase

  import ExUnit.CaptureLog

  alias Homeyard.FakeDocker
  alias Homeyard.Folders
  alias Homeyard.Machine

  @id String.duplicate("a1", 32)

  setup do
    dir = Path.join(System.tmp_dir!(), "homeyard-machine-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    apps = Application.fetch_env!(:homeyard, Homeyard.Apps)
    folders = Application.fetch_env!(:homeyard, Folders)
    Application.put_env(:homeyard, Folders, [])

    :persistent_term.erase({Machine, :logged})

    on_exit(fn ->
      Application.delete_env(:homeyard, Machine)
      Application.put_env(:homeyard, Homeyard.Apps, apps)
      Application.put_env(:homeyard, Folders, folders)
      File.rm_rf!(dir)
    end)

    %{dir: dir, apps: apps}
  end

  # Runs Homeyard in a container with these mounts, as source and destination
  defp in_container(dir, mounts, opts \\ []) do
    respond = fn "GET", "/containers/" <> _ ->
      socket = Application.fetch_env!(:homeyard, :docker_socket)

      mounts =
        for {source, destination} <- [{"/var/run/docker.sock", socket} | mounts],
            do: %{"Type" => "bind", "Source" => source, "Destination" => destination}

      {200, %{"Id" => @id, "Mounts" => opts[:described] || mounts}}
    end

    FakeDocker.start(respond)
    socket = Application.fetch_env!(:homeyard, :docker_socket)
    points = [socket | Enum.map(mounts, &elem(&1, 1))]

    # Docker can have its own disk, so the path doesn't always have its name. And
    # other containers are visible when everything is mounted.
    other = String.duplicate("b2", 32)

    mountinfo =
      ["1 1 0:32 /docker/containers/#{other}/hosts /host/x rw - btrfs /dev/x rw"] ++
        ["1 1 0:32 /containers/#{@id}/hosts /etc/hosts rw - btrfs /dev/x rw"] ++
        for point <- points,
            do: "1 1 0:32 / #{String.replace(point, " ", "\\040")} rw - btrfs /dev/x rw"

    mountinfo = Enum.join(mountinfo, "\n")

    path = Path.join(dir, "mountinfo")
    File.write!(path, opts[:mountinfo] || mountinfo)
    Application.put_env(:homeyard, Machine, container: true, mountinfo: path)
  end

  defp mkdir(dir, path), do: File.mkdir_p!(Path.join(dir, path))

  test "paths are the same without a container" do
    assert Machine.local("/mnt/music") == {:ok, "/mnt/music"}
    assert Machine.real("/mnt/music") == {:ok, "/mnt/music"}
    refute Machine.own_container?(@id)
  end

  test "converts paths with the mounts of the container", %{dir: dir} do
    in_container(dir, [{"/", "/host"}, {"/opt/homeyard data", "/var/lib/homeyard"}])

    assert Machine.local("/mnt/music") == {:ok, "/host/mnt/music"}
    assert Machine.local("/") == {:ok, "/host"}
    assert Machine.real("/host/mnt/music") == {:ok, "/mnt/music"}

    # The deepest mount is what is there
    assert Machine.local("/opt/homeyard data/apps") == {:ok, "/var/lib/homeyard/apps"}
    assert Machine.real("/var/lib/homeyard/apps") == {:ok, "/opt/homeyard data/apps"}

    # Not a folder of the machine
    assert Machine.real("/usr/bin") == :error
    assert Machine.own_container?(@id)
  end

  test "has no access to what isn't mounted", %{dir: dir} do
    in_container(dir, [{"/mnt/music", "/music"}])

    assert Machine.local("/mnt/music/a") == {:ok, "/music/a"}
    assert Machine.local("/mnt/music2") == :error
    assert Machine.local("/mnt") == :error
  end

  test "doesn't use the mounts of another container", %{dir: dir} do
    described = [
      %{"Type" => "bind", "Source" => "/mnt", "Destination" => "/elsewhere"}
    ]

    in_container(dir, [{"/", "/host"}], described: described)

    assert capture_log(fn ->
             assert Machine.local("/mnt") == :error
             refute Machine.own_container?(@id)
             assert {:error, message} = Folders.list(nil)
             assert message =~ "another container"
           end) =~ "another container"
  end

  test "says when its container can't be found", %{dir: dir} do
    in_container(dir, [{"/", "/host"}], mountinfo: "1 1 0:32 / / rw - ext4 /dev/x rw")

    capture_log(fn ->
      assert {:error, message} = Folders.list(nil)
      assert message =~ "has no ID"
    end)
  end

  describe "folders, with everything mounted" do
    setup %{dir: dir, apps: apps} do
      root = Path.join(dir, "root")
      data = Path.join(dir, "data")

      for path <- ~w(home/ann/Music home/ann/.ssh mnt/disk1/Movies etc srv/homeyard/apps),
          do: mkdir(root, path)

      mkdir(data, "apps")
      Application.put_env(:homeyard, Homeyard.Apps, Keyword.put(apps, :data_dir, data <> "/apps"))
      in_container(dir, [{"/", root}, {"/srv/homeyard", data}])
      assert {:ok, %{folders: []}} = Folders.list(nil)
      for path <- ~w(/home/ann /mnt /srv), do: assert({:ok, ^path} = Folders.add_place(path))
      %{root: root}
    end

    test "have the paths of the machine" do
      assert {:ok, %{folders: folders}} = Folders.list(nil)
      assert Enum.map(folders, & &1.path) == ["/home/ann", "/mnt", "/srv"]

      assert {:ok, %{folders: [%{path: "/home/ann/Music"}], usable: false}} =
               Folders.list("/home/ann")

      assert Folders.validate("/mnt/disk1") == {:ok, "/mnt/disk1"}

      assert {:ok, %{folders: folders}} = Folders.browse(nil)
      assert Enum.map(folders, & &1.path) == ["/home", "/mnt", "/srv"]
      assert {:ok, %{folders: []}} = Folders.browse("/srv/homeyard")

      for path <- ["/", "/etc", "/home", "/home/ann", "/home/ann/.ssh", "/srv"],
          do: assert({:error, _} = Folders.validate(path))
    end

    test "follow links on the machine, and not in the container", %{root: root} do
      for {link, target} <- [
            {"mnt/movies", "/mnt/disk1/Movies"},
            {"mnt/up", "../../../../mnt/disk1"},
            {"mnt/secrets", "/etc"},
            {"mnt/keys", "/home/ann/.ssh"},
            # Exists, but only in the container
            {"mnt/container", root <> "/mnt/disk1"}
          ],
          do: File.ln_s!(target, Path.join(root, link))

      assert Folders.validate("/mnt/movies") == {:ok, "/mnt/disk1/Movies"}
      assert Folders.validate("/mnt/up") == {:ok, "/mnt/disk1"}

      for path <- ~w(/mnt/secrets /mnt/keys /mnt/container),
          do: assert({:error, _} = Folders.validate(path))
    end

    test "are created on the machine", %{root: root} do
      assert Folders.create("/mnt/disk1", "Books") == {:ok, "/mnt/disk1/Books"}
      assert File.dir?(root <> "/mnt/disk1/Books")
    end

    test "don't include the one with the passwords of apps" do
      assert {:ok, %{usable: false, folders: []}} = Folders.list("/srv/homeyard")

      for path <- ["/srv/homeyard", "/srv/homeyard/apps"],
          do: assert({:error, _} = Folders.validate(path))
    end
  end

  test "folders can be shared one by one, and used as a whole", %{dir: dir, apps: apps} do
    # The folder for apps in the data folder is only made for the first one
    for path <- ["media/Movies", "data", "mnt/a"], do: mkdir(dir, path)
    data = Path.join(dir, "data")
    Application.put_env(:homeyard, Homeyard.Apps, Keyword.put(apps, :data_dir, data <> "/apps"))

    in_container(dir, [
      {"/tank/media", dir <> "/media"},
      {"/opt/homeyard", data},
      {"/mnt", dir <> "/mnt"}
    ])

    assert {:ok, %{folders: folders}} = Folders.list(nil)
    assert Enum.map(folders, & &1.path) == ["/tank/media", "/mnt"]
    assert {:error, message} = Folders.browse(nil)
    assert message =~ "volumes"

    assert {:ok, %{usable: true, folders: [%{path: "/tank/media/Movies"}]}} =
             Folders.list("/tank/media")

    assert Folders.validate("/tank/media") == {:ok, "/tank/media"}

    for path <- ["/tank", "/opt/homeyard", "/tank/media/../other"],
        do: assert({:error, _} = Folders.validate(path))
  end

  test "says when no folders are shared", %{dir: dir} do
    in_container(dir, [])
    assert {:error, message} = Folders.list(nil)
    assert message =~ "volumes"
  end
end
