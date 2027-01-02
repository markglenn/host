defmodule Homeyard.Apps.GpuTest do
  # Not async, as the machine is the same for every test
  use Homeyard.DataCase

  alias Homeyard.Apps
  alias Homeyard.Apps.GpuAccess
  alias Homeyard.Gpu

  @moduletag :tmp_dir

  @compose """
  services:
    server:
      image: app:1
    database:
      image: db:1
  """

  setup %{tmp_dir: dir} do
    old = Application.fetch_env!(:homeyard, Gpu)
    Application.put_env(:homeyard, Gpu, sys: Path.join(dir, "sys"), dev: Path.join(dir, "dri"))
    on_exit(fn -> Application.put_env(:homeyard, Gpu, old) end)
  end

  defp docker(runtimes) do
    Homeyard.FakeDocker.start(fn
      "GET", "/info" -> {200, %{"Runtimes" => Map.new(runtimes, &{&1, %{}})}}
      "GET", "/containers/json" <> _ -> {200, []}
      "GET", "/volumes" <> _ -> {200, %{Volumes: []}}
    end)
  end

  # A card as Linux shows it, and its device
  defp card(dir, name, vendor, opts \\ []) do
    sys = Path.join([dir, "sys", name, "device"])
    File.mkdir_p!(sys)
    File.write!(Path.join(sys, "vendor"), vendor <> "\n")
    File.mkdir_p!(Path.join(dir, "dri"))
    if opts[:device] != false, do: File.write!(Path.join([dir, "dri", name]), "")
  end

  defp server(text), do: YamlElixir.read_from_string!(text)["services"]["server"]

  test "finds the cards of this machine", %{tmp_dir: dir} do
    docker(["runc"])
    assert Gpu.list() == []

    card(dir, "renderD128", "0x8086")
    card(dir, "renderD129", "0x8086")
    # Such as one of a virtual machine
    card(dir, "renderD130", "0x1af4")
    %{gid: gid} = File.stat!(Path.join(dir, "dri/renderD128"))
    groups = if gid == 0, do: [], else: [gid]
    assert Gpu.list() == [%{vendor: "Intel", kind: :dri, ready?: true, groups: groups}]
  end

  test "one that Homeyard or Docker can't reach isn't ready", %{tmp_dir: dir} do
    docker(["runc"])
    card(dir, "renderD128", "0x1002", device: false)
    card(dir, "renderD129", "0x10de")
    assert [%{vendor: "AMD", ready?: false}, %{vendor: "NVIDIA", ready?: false}] = Gpu.list()
  end

  test "NVIDIA is ready with its toolkit" do
    docker(["runc", "nvidia"])
    assert [%{vendor: "NVIDIA", kind: :nvidia, ready?: true}] = Gpu.list()
  end

  test "is added to the Compose file, and taken out again" do
    gpus = [
      %{vendor: "AMD", kind: :dri, ready?: true, groups: [104]},
      %{vendor: "Intel", kind: :dri, ready?: true, groups: [104, 105]},
      %{vendor: "NVIDIA", kind: :nvidia, ready?: true, groups: []}
    ]

    on = GpuAccess.put(@compose, true, gpus)
    assert GpuAccess.on?(on)
    refute GpuAccess.on?(@compose)
    server = server(on)
    assert server["devices"] == ["/dev/dri:/dev/dri"]
    assert server["group_add"] == ["104", "105"]

    assert [%{"driver" => "nvidia", "count" => "all"}] =
             server["deploy"]["resources"]["reservations"]["devices"]

    # Only what is opened gets it
    assert YamlElixir.read_from_string!(on)["services"]["database"] == %{"image" => "db:1"}

    assert GpuAccess.put(on, true, gpus) == on
    off = GpuAccess.put(on, false, gpus)
    assert YamlElixir.read_from_string!(off) == YamlElixir.read_from_string!(@compose)
    assert GpuAccess.put(@compose, false, gpus) == @compose
  end

  test "keeps what the file already has" do
    text = """
    services:
      server:
        image: app:1
        devices: ["/dev/dvb:/dev/dvb"]
        deploy: {resources: {limits: {memory: 1g}}}
    """

    gpus = [
      %{vendor: "Intel", kind: :dri, ready?: true, groups: [104]},
      %{vendor: "NVIDIA", kind: :nvidia, ready?: true, groups: []}
    ]

    on = GpuAccess.put(text, true, gpus)
    assert server(on)["devices"] == ["/dev/dvb:/dev/dvb", "/dev/dri:/dev/dri"]
    assert server(on)["deploy"]["resources"]["limits"] == %{"memory" => "1g"}
    off = GpuAccess.put(on, false, [])
    assert YamlElixir.read_from_string!(off) == YamlElixir.read_from_string!(text)
  end

  test "an app still starts when its card is gone, and gets it back" do
    card = %{vendor: "Intel", kind: :dri, ready?: true, groups: [104]}
    on = GpuAccess.put(@compose, true, [card])
    gone = GpuAccess.put(on, true, [%{card | ready?: false}])
    assert GpuAccess.on?(gone)
    assert server(gone) == %{"image" => "app:1"}
    assert server(GpuAccess.put(gone, true, [card])) == server(on)
  end

  describe "an installed app" do
    setup %{tmp_dir: dir} do
      config = Application.fetch_env!(:homeyard, Apps)
      for key <- [:data_dir, :backups_dir], do: File.rm_rf!(config[key])
      on_exit(fn -> for key <- [:data_dir, :backups_dir], do: File.rm_rf!(config[key]) end)
      docker(["runc"])
      Apps.subscribe()
      card(dir, "renderD128", "0x8086")
      %{compose_file: Path.join(config[:data_dir], "jellyfin/docker-compose.yml")}
    end

    defp finished(result, id, action) do
      with :ok <- result do
        assert_receive {:app_finished, ^id, ^action, result}, 5_000
        result
      end
    end

    defp installed, do: Enum.find(Apps.list_installed(), &(&1.id == "jellyfin"))

    test "gets it when that is chosen, also later", %{compose_file: file} do
      assert :ok = "jellyfin" |> Apps.install() |> finished("jellyfin", :install)
      before = File.read!(file)
      refute Apps.gpu?(installed())

      assert :ok = "jellyfin" |> Apps.change_gpu(true) |> finished("jellyfin", :configure)
      assert Apps.gpu?(installed())
      assert server(File.read!(file))["devices"] == ["/dev/dri:/dev/dri"]

      # Other changes leave it
      values = %{"TZ" => "Europe/Amsterdam"}

      assert :ok =
               "jellyfin" |> Apps.change_values(values) |> finished("jellyfin", :configure)

      assert Apps.gpu?(installed())

      assert :ok = "jellyfin" |> Apps.change_gpu(false) |> finished("jellyfin", :configure)

      assert YamlElixir.read_from_string!(File.read!(file)) ==
               YamlElixir.read_from_string!(before)
    end

    test "can have it from the start, and keeps it in an update", %{compose_file: file} do
      result = Apps.install("jellyfin", %{}, nil, %{}, true)
      assert :ok = finished(result, "jellyfin", :install)
      assert Apps.gpu?(installed())

      # As if an older version was installed
      manifest = file |> Path.dirname() |> Path.join("app.yml")
      old = Jason.decode!(File.read!(manifest))
      File.write!(manifest, Jason.encode!(%{old | "version" => "1"}))

      assert :ok = "jellyfin" |> Apps.update(backup: false) |> finished("jellyfin", :update)
      assert installed().version != "1"
      assert server(File.read!(file))["devices"] == ["/dev/dri:/dev/dri"]
    end

    test "doesn't get it without a card, or when it can't use one", %{tmp_dir: dir} do
      assert {:error, "Sonarr can't use" <> _} = Apps.install("sonarr", %{}, nil, %{}, true)
      File.rm_rf!(Path.join(dir, "sys"))
      assert {:error, "This machine" <> _} = Apps.install("jellyfin", %{}, nil, %{}, true)
      assert {:error, :not_found} = Apps.change_gpu("gone", true)
    end
  end
end
