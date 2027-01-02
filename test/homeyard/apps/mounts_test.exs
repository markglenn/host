defmodule Homeyard.Apps.MountsTest do
  use ExUnit.Case, async: true

  alias Homeyard.Apps.App
  alias Homeyard.Apps.Mounts

  @photos Path.expand("../../support/catalog/photos", __DIR__)

  setup do
    {:ok, app} = App.read(@photos)
    %{folders: app.folders, compose: App.compose(app)}
  end

  defp read(text), do: YamlElixir.read_from_string!(text)

  test "reads folders as a path or a map" do
    assert Mounts.folder("/music:ro") ==
             {:ok,
              %{path: "/music", description: nil, read_only: true, data: false, standard: :music}}

    assert {:ok, %{path: "/data", data: true, description: "Photos"}} =
             Mounts.folder(%{"path" => "/data", "data" => true, "description" => "Photos"})

    for folder <- [
          "data",
          "/",
          "/a:b",
          %{},
          %{"path" => 1},
          nil,
          %{"path" => "/a", "description" => 1}
        ],
        do: assert(Mounts.folder(folder) == :error)
  end

  test "knows which standard folder is meant" do
    standard = fn folder ->
      {:ok, folder} = Mounts.folder(folder)
      folder.standard
    end

    assert standard.("/media/movies") == :movies
    assert standard.("/data/tvshows") == :shows
    assert standard.("/TV:ro") == :shows
    assert standard.("/downloads") == nil
    assert standard.(%{"path" => "/folder", "data" => true, "standard" => "files"}) == :files
    assert standard.(%{"path" => "/music", "standard" => "other"}) == nil

    # The app manages those itself
    assert standard.(%{"path" => "/photos", "data" => true}) == nil
  end

  test "changes only the server, and goes back", %{folders: folders, compose: compose} do
    connected = Mounts.connect(compose, folders, %{"/data" => "/mnt/$x"})
    assert Mounts.connected(connected) == %{"/data" => "/mnt/$x"}

    before = read(compose)
    new = read(connected)

    assert [%{"type" => "bind", "read_only" => false} = bind, "cache:/cache"] =
             new["services"]["server"]["volumes"]

    assert bind["bind"] == %{"create_host_path" => false}
    assert new["services"]["database"] == before["services"]["database"]
    assert new["volumes"] == before["volumes"]

    # Also after it was changed again
    again = Mounts.connect(connected, folders, %{"/data" => "/mnt/b"})
    assert Mounts.connected(again) == %{"/data" => "/mnt/b"}
    assert again |> Mounts.connect(folders, %{}) |> read() == before
  end

  test "leaves a file alone that needs no change", %{folders: folders, compose: compose} do
    assert Mounts.connect(compose, folders, %{}) == compose
    connected = Mounts.connect(compose, folders, %{"/data" => "/mnt/a"})
    assert Mounts.connect(connected, folders, %{"/data" => "/mnt/a"}) == connected
  end

  test "never gives the server the volume of a database", %{folders: folders, compose: compose} do
    connected = Mounts.connect(compose, folders, %{"/extra" => "/mnt/a"})
    assert %{"read_only" => true} = List.last(read(connected)["services"]["server"]["volumes"])
    assert connected |> Mounts.connect(folders, %{}) |> read() == read(compose)
  end

  test "finds the volume in files from before it was kept" do
    {:ok, folder} = Mounts.folder("/data/tv")

    older = """
    {"services": {"server": {"volumes": [
      "config:/config", {"type": "bind", "source": "/mnt/tv", "target": "/data/tv"}
    ]}}, "volumes": {"config": {}, "data-tv": {}}}
    """

    assert read(Mounts.connect(older, [folder], %{}))["services"]["server"]["volumes"] ==
             ["config:/config", "data-tv:/data/tv"]
  end

  test "doesn't see a volume as a connected folder" do
    compose = """
    services:
      server:
        volumes:
          - {type: volume, source: library, target: /data}
    """

    assert Mounts.connected(compose) == %{}
    assert Mounts.connected("services: {server: {image: a}}") == %{}
  end
end
