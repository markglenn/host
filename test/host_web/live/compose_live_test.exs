defmodule HostWeb.ComposeLiveTest do
  use HostWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Host.Apps

  setup do
    dir = Application.fetch_env!(:host, Apps)[:data_dir]
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    Host.FakeDocker.start(fn
      "GET", "/volumes" <> _ -> {200, %{Volumes: []}}
      "GET", "/containers/json" <> _ -> {200, []}
    end)

    File.write!(Path.join(dir, "variables.json"), ~s({"PASS": {"Required": true}, "TZ": {}}))

    File.write!(Path.join(dir, "config.json"), ~s({"services": {"web": {"image": "shop:2",
      "privileged": true, "ports": [{"target": 80, "published": "41900"}]}}}))

    Apps.subscribe()
    %{dir: dir}
  end

  test "checks a Compose file, and installs it", %{conn: conn, dir: dir} do
    {:ok, view, _html} = live(conn, ~p"/store")

    {:ok, view, _html} =
      view
      |> element("a", "Add from a Compose file")
      |> render_click()
      |> follow_redirect(conn)

    form = form(view, "#compose-form", %{name: "Shop", text: "services: {web: {image: x}}"})
    render_submit(form)
    assert has_element?(view, "#warnings", "full control")
    assert has_element?(view, "#review", "41900, for only this machine")
    assert has_element?(view, "#variables", "Needed")
    refute view |> element("#variable-TZ") |> render() =~ ~s(value="")

    # Something else has to be checked again
    view |> element("#compose-form") |> render_change(%{env_variables: "PASS=abc\nOTHER=1"})
    refute has_element?(view, "#review")
    refute has_element?(view, "button", "Install")
    assert view |> element("#variable-PASS") |> render() =~ ~s(value="abc")

    view |> element("#compose-form") |> render_submit()
    view |> element("button", "Install anyway") |> render_click()
    assert_receive {:app_finished, "shop", :install, :ok}, 5_000
    assert_redirect(view, ~p"/store/shop")
    assert File.read!(Path.join(dir, "shop/.env")) =~ "OTHER=1\nPASS=abc\n"

    {:ok, view, _html} = live(conn, ~p"/store/shop")
    assert has_element?(view, "h1", "Shop")
    assert has_element?(view, "button", "Back up now")
  end

  test "picks other folders", %{conn: conn, dir: dir} do
    root = Path.join(System.tmp_dir!(), "host-pick-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "media"))
    config = Application.get_env(:host, Host.Folders, [])
    Application.put_env(:host, Host.Folders, Keyword.put(config, :roots, [root]))

    on_exit(fn ->
      Application.put_env(:host, Host.Folders, config)
      File.rm_rf!(root)
    end)

    File.write!(Path.join(dir, "config.json"), ~s({"services": {"web": {"image": "shop:2",
      "volumes": [{"type": "bind", "source": "/path/to/media", "target": "/media"},
                  {"type": "bind", "source": "/etc/localtime", "target": "/etc/localtime"}]}}}))

    {:ok, view, _html} = live(conn, ~p"/store/new")

    view
    |> form("#compose-form", %{name: "Shop", text: "services: {web: {image: x}}"})
    |> render_submit()

    assert has_element?(view, "#review", "This folder isn't there")
    refute has_element?(view, "#review button[phx-value-key='/etc/localtime']")

    view |> element("#review button", "Change") |> render_click()
    view |> element("#folder-picker button", root) |> render_click()
    view |> element("#folder-picker button", "media") |> render_click()
    view |> element("#folder-picker button", "Use this folder") |> render_click()

    refute has_element?(view, "#folder-picker")
    assert has_element?(view, "#review", Path.join(root, "media"))
    assert has_element?(view, "#review", "Instead of")

    view |> element("#review button", "Undo") |> render_click()
    assert has_element?(view, "#review", "This folder isn't there")
  end

  test "shows what is wrong", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store/new")
    view |> form("#compose-form", %{name: "Shop", text: "nothing"}) |> render_submit()
    assert has_element?(view, "[role=alert]", "has no services")
  end
end
