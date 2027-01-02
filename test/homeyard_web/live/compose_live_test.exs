defmodule HomeyardWeb.ComposeLiveTest do
  use HomeyardWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Homeyard.Apps

  setup do
    dir = Application.fetch_env!(:homeyard, Apps)[:data_dir]
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    backups = Application.fetch_env!(:homeyard, Apps)[:backups_dir]
    on_exit(fn -> Enum.each([dir, backups], &File.rm_rf!/1) end)

    Homeyard.FakeDocker.start(fn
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
    assert has_element?(view, "#review", "For only this machine")
    assert has_element?(view, "#variables", "Needed")
    refute view |> element("#variable-TZ") |> render() =~ ~s(value="")

    # Something else has to be checked again
    view |> element("#compose-form") |> render_change(%{env_variables: "PASS=abc\nOTHER=1"})
    refute has_element?(view, "#review")
    refute has_element?(view, "button", "Install")
    assert view |> element("#variable-PASS") |> render() =~ ~s(value="abc")

    view |> element("#compose-form") |> render_submit()
    view |> element("button", "Install anyway") |> render_click()
    assert_finished({:app_finished, "shop", :install, :ok})
    assert_redirect(view, ~p"/manage/shop")
    assert File.read!(Path.join(dir, "shop/.env")) =~ "OTHER=1\nPASS=abc\n"

    {:ok, view, _html} = live(conn, ~p"/manage/shop")
    assert has_element?(view, "h1", "Shop")
    view |> element("button", "Backups") |> render_click()
    assert has_element?(view, "button", "Back up now")
  end

  test "gets the file from a link, and checks it", %{conn: conn} do
    url =
      Homeyard.FakeService.start(fn
        %{request_path: "/shop/compose.yml"} -> {200, "services: {web: {image: linked}}"}
        _ -> {404, ""}
      end)

    {:ok, view, _html} = live(conn, ~p"/store/new")
    view |> form("#link-form", %{link: url <> "/gone.yml"}) |> render_submit()
    render_async(view)
    assert has_element?(view, "#link-form [role=alert]", "nothing at that link")
    refute has_element?(view, "#review")

    view |> form("#link-form", %{link: url <> "/shop/compose.yml"}) |> render_submit()
    render_async(view)
    refute has_element?(view, "#link-form [role=alert]")
    assert has_element?(view, "#link-form [role=status]", "Homeyard has the file")
    assert view |> element("#compose-text") |> render() =~ "image: linked"
    assert view |> element("#compose-name") |> render() =~ ~s(value="Shop")
    # As if it was pasted
    assert has_element?(view, "#warnings", "full control")
    assert has_element?(view, "button", "Install anyway")
  end

  test "edits an installed app", %{conn: conn, dir: dir} do
    attrs = %{
      name: "Shop",
      logo: "",
      text: "services: {web: {image: x}}",
      variables: %{"PASS" => "abc", "OTHER" => "it's"}
    }

    {:ok, "shop"} = Apps.install_compose(attrs)
    assert_finished({:app_finished, "shop", :install, :ok})

    {:ok, view, _html} = live(conn, ~p"/manage/shop")

    {:ok, view, _html} =
      view
      |> element("a", "Edit")
      |> render_click()
      |> follow_redirect(conn, ~p"/store/shop/edit")

    # It is as it was installed, with the variables that the file doesn't name
    assert view |> element("#variable-PASS") |> render() =~ ~s(value="abc")
    assert view |> element("#compose-env") |> render() =~ "OTHER="
    refute view |> element("#compose-env") |> render() =~ "PASS="
    assert has_element?(view, "button", "Save and restart")

    change = fn port ->
      view |> form("#ports-form") |> render_change(%{"ports" => %{"web/80/tcp" => port}})
    end

    change.("99999")
    assert has_element?(view, "#ports-form [role=alert]", "Use a number")
    assert has_element?(view, "button[disabled]", "Save and restart")
    change.("41940")
    assert has_element?(view, "#ports-form", "instead of 41900")

    assert has_element?(view, "#backup-form input[checked]")
    view |> form("#backup-form") |> render_change(%{"backup" => "false"})
    assert has_element?(view, "#backup-form", "can't undo changes to its data")
    view |> form("#backup-form") |> render_change(%{"backup" => "true"})

    view |> element("button", "Save and restart") |> render_click()
    assert_finished({:app_finished, "shop", :edit, :ok})
    assert [%{kind: :edit}] = Apps.list_backups("shop")
    assert_redirect(view, ~p"/manage/shop")

    assert File.read!(Path.join(dir, "shop/docker-compose.yml")) =~ "41940"
    env = File.read!(Path.join(dir, "shop/.env"))
    assert env =~ "PASS=abc\n"
    assert env =~ "OTHER=it's\n"

    assert {:error, {:live_redirect, %{to: "/store"}}} = live(conn, ~p"/store/gone/edit")
  end

  test "picks other folders", %{conn: conn, dir: dir} do
    root = Path.join(System.tmp_dir!(), "homeyard-pick-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "media"))
    config = Application.get_env(:homeyard, Homeyard.Folders, [])
    Application.put_env(:homeyard, Homeyard.Folders, Keyword.put(config, :roots, [root]))

    on_exit(fn ->
      Application.put_env(:homeyard, Homeyard.Folders, config)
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
