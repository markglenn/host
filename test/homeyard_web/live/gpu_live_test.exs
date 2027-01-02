defmodule HomeyardWeb.GpuLiveTest do
  use HomeyardWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Homeyard.Apps
  alias Homeyard.Gpu

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    data_dir = Application.fetch_env!(:homeyard, Apps)[:data_dir]
    File.rm_rf!(data_dir)
    old = Application.fetch_env!(:homeyard, Gpu)
    Application.put_env(:homeyard, Gpu, sys: dir, dev: dir)

    on_exit(fn ->
      Application.put_env(:homeyard, Gpu, old)
      File.rm_rf!(data_dir)
    end)

    Apps.subscribe()
  end

  defp docker(runtimes) do
    Homeyard.FakeDocker.start(fn
      "GET", "/info" -> {200, %{"Runtimes" => Map.new(runtimes, &{&1, %{}})}}
      "GET", "/volumes" <> _ -> {200, %{Volumes: []}}
      "GET", _path -> {200, []}
    end)
  end

  defp card(dir, vendor) do
    File.mkdir_p!(Path.join(dir, "renderD128/device"))
    File.write!(Path.join(dir, "renderD128/device/vendor"), vendor)
  end

  test "is offered when installing, and changed later", %{conn: conn, tmp_dir: dir} do
    docker(["runc"])
    card(dir, "0x8086")
    {:ok, view, _html} = live(conn, ~p"/store/jellyfin")
    assert has_element?(view, "#gpu", "Let Jellyfin use the graphics of Intel")
    refute has_element?(view, "#gpu input[checked]")
    view |> element("#gpu-form") |> render_change(%{"gpu" => "true"})
    refute has_element?(view, "#gpu-form button")
    render_click(view, "install", %{"id" => "jellyfin"})
    assert_receive {:app_finished, "jellyfin", :install, :ok}, 5_000

    {:ok, view, _html} = live(conn, ~p"/store/jellyfin")
    assert has_element?(view, "#gpu input[checked]")
    view |> element("#gpu-form") |> render_change(%{"gpu" => "false"})
    assert has_element?(view, "#gpu-form button", "Save and restart")
    view |> element("#gpu-form") |> render_submit(%{"gpu" => "false"})
    assert_receive {:app_finished, "jellyfin", :configure, :ok}, 5_000
    refute Apps.gpu?(hd(Apps.list_installed()))
  end

  test "says what is missing", %{conn: conn, tmp_dir: dir} do
    docker(["runc"])
    {:ok, view, _html} = live(conn, ~p"/store/jellyfin")
    assert has_element?(view, "#gpu", "Homeyard found no card")
    refute has_element?(view, "#gpu-form")

    card(dir, "0x10de")
    {:ok, view, _html} = live(conn, ~p"/store/jellyfin")
    assert has_element?(view, "#gpu a", "NVIDIA Container Toolkit")
    refute has_element?(view, "#gpu-form")

    # Not for an app that can't use one
    {:ok, view, _html} = live(conn, ~p"/store/sonarr")
    refute has_element?(view, "#gpu")
  end
end
