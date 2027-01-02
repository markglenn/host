defmodule HomeyardWeb.StoreLiveTest do
  use HomeyardWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Homeyard.Apps

  setup do
    data_dir = Application.fetch_env!(:homeyard, Apps)[:data_dir]
    File.rm_rf!(data_dir)
    on_exit(fn -> File.rm_rf!(data_dir) end)

    Apps.subscribe()
  end

  # The page in Manage that the store goes to once an app is installed
  defp open_installed(store, conn, id) do
    assert_redirect(store, "/manage/#{id}", 5_000)
    {:ok, view, _html} = live(conn, "/manage/#{id}")
    view
  end

  test "installs and uninstalls an app", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store")
    view |> element("#app-working") |> render_click()
    assert_patch(view, ~p"/store/working")

    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "working", :install, :ok})
    view = open_installed(view, conn, "working")
    assert render(view) =~ "Sign in to The working app"

    view |> element("button", "Uninstall") |> render_click()
    view |> element("button", "Uninstall and keep data") |> render_click()
    assert_finished({:app_finished, "working", :uninstall, :ok})

    # Where it can be installed again
    assert_redirect(view, ~p"/store/working", 5_000)
    {:ok, view, _html} = live(conn, ~p"/store/working")
    assert has_element?(view, "button", "Install")
    refute render(view) =~ "Sign in to"
    assert {:error, {:live_redirect, %{to: "/store/working"}}} = live(conn, ~p"/manage/working")
  end

  test "shows why an install failed", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store/broken")
    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "broken", :install, {:error, _}})
    assert render(view) =~ "pull access denied"
  end

  test "explains the port of an app on the network of the machine", %{conn: conn} do
    config = Application.fetch_env!(:homeyard, Apps)
    on_exit(fn -> Application.put_env(:homeyard, Apps, config) end)
    dir = Path.join(config[:data_dir], ".test-catalog")
    File.mkdir_p!(dir)
    File.cp_r!(Path.join(config[:catalog_dir], "working"), Path.join(dir, "working"))
    File.write!(Path.join(dir, "working/app.yml"), "\nhost_network: true\n", [:append])
    Application.put_env(:homeyard, Apps, Keyword.put(config, :catalog_dir, dir))

    {:ok, view, _html} = live(conn, ~p"/store/working")
    assert view |> element("#port") |> render() =~ "Port 41000"
    refute has_element?(view, "#port-form")
  end

  test "finds apps by category and by searching all of them", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store")
    assert has_element?(view, "#app-sonarr")
    refute has_element?(view, "#app-firefox")

    form = element(view, "#store-filter")
    render_change(form, %{search: "", category: "Desktop apps"})
    assert has_element?(view, "#app-firefox")
    refute has_element?(view, "#app-sonarr")

    render_change(form, %{search: "SONARR", category: "Desktop apps"})
    assert has_element?(view, "#app-sonarr")
    refute has_element?(view, "#app-firefox")
  end

  test "looks for new apps when asked to", %{conn: conn} do
    config = Application.fetch_env!(:homeyard, Apps)
    on_exit(fn -> Application.put_env(:homeyard, Apps, config) end)
    {:ok, view, _html} = live(conn, ~p"/store")
    refute has_element?(view, "#app-new")

    dir = Path.join(config[:data_dir], ".new-catalog")
    File.mkdir_p!(dir)
    File.cp_r!(Path.join(config[:catalog_dir], "working"), Path.join(dir, "new"))
    manifest = Path.join(dir, "new/app.yml")
    File.write!(manifest, String.replace(File.read!(manifest), "id: working", "id: new"))
    Application.put_env(:homeyard, Apps, Keyword.put(config, :catalog_dir, dir))

    view |> element("#refresh button", "Check for updates") |> render_click()
    assert render_async(view) =~ "were updated"
    assert_receive :catalog_changed
    assert has_element?(view, "#app-new")

    # There is no address in the tests
    Application.put_env(:homeyard, Apps, Keyword.delete(config, :catalog_dir))
    view |> element("#refresh button", "Check for updates") |> render_click()
    assert render_async(view) =~ "be downloaded"

    # And nothing was downloaded before
    {:ok, view, _html} = live(conn, ~p"/store")
    assert has_element?(view, "#catalog-status", "couldn't download")
    view |> element("#catalog-status button", "Try again") |> render_click()
    render_async(view)
    assert has_element?(view, "#catalog-status button", "Try again")
  end

  test "shows where apps are from", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/store")
    assert has_element?(view, "#app-working", "Homeyard")
    assert has_element?(view, "#app-sonarr", "LinuxServer.io")

    # Those of Homeyard are first
    [{working, _}] = Regex.run(~r/id="app-working"/, html, return: :index)
    [{first, _} | _] = Regex.run(~r/id="app-changedetection-io"/, html, return: :index)
    assert working < first

    form = element(view, "#store-filter")
    render_change(form, %{search: "", category: "web", source: "homeyard"})
    assert has_element?(view, "#app-working")
    refute has_element?(view, "#app-sonarr")

    render_change(form, %{search: "o", category: "web", source: "linuxserver"})
    refute has_element?(view, "#app-working")
    assert has_element?(view, "#app-sonarr")
  end

  test "shows screenshots until the app is installed", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store/working")

    assert has_element?(
             view,
             ~s(#screenshots img[src^="/catalog/working/home.webp?v="][alt="Home"])
           )

    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "working", :install, :ok})
    view = open_installed(view, conn, "working")
    refute has_element?(view, "#screenshots")
  end

  test "opens a screenshot with its own address", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store/working")
    refute has_element?(view, "#screenshot")
    view |> element("#port-form") |> render_change(%{port: "4567"})

    view |> element("#screenshots button") |> render_click()
    assert_patch(view, ~p"/store/working?image=home.webp")
    assert has_element?(view, "#screenshot-title", "Home")
    assert has_element?(view, ~s(#screenshot img[src^="/catalog/working/home.webp?v="]))

    # The browser goes back once, also when it is closed twice
    render_click(view, "close-screenshot")
    assert_push_event(view, "history-back", %{})
    render_click(view, "close-screenshot")
    refute_push_event(view, "history-back", %{}, 50)

    render_patch(view, ~p"/store/working")
    refute has_element?(view, "#screenshot")
    assert has_element?(view, ~s(#port-form input[value="4567"]))
  end

  test "closes a screenshot that was opened by its address", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store/working?image=home.webp")
    assert has_element?(view, "#screenshot")
    render_click(view, "close-screenshot")
    assert_patch(view, ~p"/store/working")
    refute has_element?(view, "#screenshot")

    {:ok, view, _html} = live(conn, ~p"/store/working?image=other.webp")
    refute has_element?(view, "#screenshot")
  end

  test "gives a screenshot another address when it is replaced", %{conn: conn} do
    config = Application.fetch_env!(:homeyard, Apps)
    on_exit(fn -> Application.put_env(:homeyard, Apps, config) end)
    dir = Path.join(config[:data_dir], ".test-catalog")
    File.mkdir_p!(dir)
    File.cp_r!(Path.join(config[:catalog_dir], "working"), Path.join(dir, "working"))
    Application.put_env(:homeyard, Apps, Keyword.put(config, :catalog_dir, dir))

    address = fn ->
      {:ok, view, _html} = live(conn, ~p"/store/working")
      html = view |> element("#screenshots img") |> render()
      [address] = Regex.run(~r{/catalog/[^"]+}, html)
      address
    end

    before = address.()
    assert address.() == before

    # The version of the app is still the same
    File.write!(Path.join(dir, "working/home.webp"), "another", [:append])
    assert address.() != before
    assert conn |> get(address.()) |> response(200) =~ "another"
  end

  test "serves only the screenshots of an app", %{conn: conn} do
    conn = get(conn, "/catalog/working/home.webp?v=1.0")
    assert response(conn, 200) =~ "WEBP"
    assert response_content_type(conn, :webp)

    for path <- [
          "working/app.yml",
          "working/other.webp",
          "gone/home.webp",
          "working/..%2Fapp.yml"
        ],
        do: assert(conn |> get("/catalog/" <> path) |> response(404))
  end

  test "installs an app of LinuxServer.io", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store/sonarr")
    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "sonarr", :install, :ok})
    view = open_installed(view, conn, "sonarr")
    assert has_element?(view, "button", "Uninstall")
    assert [%{id: "sonarr", source: :linuxserver}] = Apps.list_installed()
  end

  test "offers the timezones, with that of Homeyard as the default", %{conn: conn} do
    Homeyard.Timezone.put("Asia/Tokyo")
    {:ok, view, _html} = live(conn, ~p"/store/code-server")
    assert has_element?(view, ~s(select#env-TZ option[value=""]), "Same as Homeyard (Asia/Tokyo)")

    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "code-server", :install, :ok})
    view = open_installed(view, conn, "code-server")
    refute has_element?(view, "#env-TZ option[selected]")

    # It keeps what it has, until another one is chosen
    Homeyard.Timezone.put("Europe/Paris")
    Homeyard.FakeDocker.start(fn "GET", "/containers/json" <> _ -> {200, []} end)
    {:ok, view, _html} = live(conn, ~p"/manage/code-server")
    assert has_element?(view, ~s(#env-TZ option[value="Asia/Tokyo"][selected]))
    refute has_element?(view, "#environment-form button")

    # An older name isn't in the list
    view |> element("#environment-form") |> render_submit(%{env: %{"TZ" => "US/Eastern"}})
    assert_finished({:app_finished, "code-server", :configure, :ok})
    {:ok, view, _html} = live(conn, ~p"/manage/code-server")
    assert has_element?(view, ~s(#env-TZ option[value="US/Eastern"][selected]))
  end

  test "asks for the variables of an app", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store/code-server")
    form = element(view, "#environment-form")

    assert has_element?(
             view,
             "#environment-optional-code-server-new",
             "Example: /config/workspace"
           )

    assert has_element?(view, "#environment-managed-code-server-new", "HASHED_PASSWORD")

    render_change(form, %{env: %{"PASSWORD" => "\"x"}})
    view |> element("button", "Install") |> render_click()
    assert render(view) =~ "PASSWORD can&#39;t start with a quote"

    render_change(form, %{env: %{"PASSWORD" => "my own password"}})
    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "code-server", :install, :ok})
    view = open_installed(view, conn, "code-server")
    form = element(view, "#environment-form")
    refute has_element?(view, "#environment-form button")
    assert has_element?(view, ~s(#env-PASSWORD[value="my own password"]))

    # An app without volumes or containers
    Homeyard.FakeDocker.start(fn "GET", "/containers/json" <> _ -> {200, []} end)
    values = %{"PASSWORD" => "another one", "DEFAULT_WORKSPACE" => "/config/x"}
    render_change(form, %{env: values})
    assert has_element?(view, "#environment-form button", "Save and restart")
    render_submit(form, %{env: values})
    assert_finished({:app_finished, "code-server", :configure, :ok})
    refute has_element?(view, "#environment-form button")
    view |> element("button", "Show") |> render_click()
    assert has_element?(view, "dd", "another one")
  end

  test "asks where files live, and fills in the folders of apps", %{conn: conn} do
    [root] = Application.fetch_env!(:homeyard, Homeyard.Folders)[:roots]
    File.rm_rf!(root)
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    shows = Path.join(root, "Files/Shows")

    # It manages its own files, so those of the user aren't for it
    {:ok, view, _html} = live(conn, ~p"/store/photos")
    refute has_element?(view, "#files-folder")

    {:ok, view, _html} = live(conn, ~p"/store/sonarr")
    view |> element("#files-folder form") |> render_submit(%{path: "/etc"})
    assert has_element?(view, "#files-folder [role=alert]", "folders of the system")
    view |> element("#files-folder form") |> render_submit(%{path: root <> "/Files"})
    refute has_element?(view, "#files-folder")
    assert has_element?(view, "#folders", shows)

    # It is only asked once, and can be changed
    {:ok, view, _html} = live(conn, ~p"/store/sonarr")
    refute has_element?(view, "#files-folder")
    assert has_element?(view, "#folders", shows)
    assert has_element?(view, ~s(button[aria-label="Disconnect /tv"]))

    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "sonarr", :install, :ok})
    app = Enum.find(Apps.list_installed(), &(&1.id == "sonarr"))
    assert Apps.connected_folders(app) == %{"/tv" => shows}
  end

  test "connects a folder that is made in the picker", %{conn: conn} do
    [root] = Application.fetch_env!(:homeyard, Homeyard.Folders)[:roots]
    File.rm_rf!(root)
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)

    {:ok, view, _html} = live(conn, ~p"/store/sonarr")
    view |> element(~s(button[aria-label="Pick a folder for /tv"])) |> render_click()
    view |> element("#folder-picker button", root) |> render_click()
    assert has_element?(view, "#folder-picker button[disabled]", "Use this folder")

    view |> element("#folder-picker form") |> render_submit(%{name: "../out"})
    assert has_element?(view, "#folder-picker [role=alert]")
    view |> element("#folder-picker form") |> render_submit(%{name: "Shows"})
    view |> element("#folder-picker button", "Use this folder") |> render_click()
    refute has_element?(view, "#folder-picker")
    assert has_element?(view, "#folders", Path.join(root, "Shows"))

    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "sonarr", :install, :ok})
    view = open_installed(view, conn, "sonarr")
    assert has_element?(view, "#folders", Path.join(root, "Shows"))
    refute has_element?(view, "button", "Save and restart")

    view |> element("button", "Disconnect") |> render_click()
    view |> element("button", "Save and restart") |> render_click()
    assert_finished({:app_finished, "sonarr", :connect, :ok})
    refute has_element?(view, "#folders", Path.join(root, "Shows"))
  end

  test "adds the first place from the picker, and keeps its folder without it", %{conn: conn} do
    config = Application.fetch_env!(:homeyard, Homeyard.Folders)
    [root] = config[:roots]
    shows = Path.join(root, "Shows")
    File.mkdir_p!(shows)
    Application.put_env(:homeyard, Homeyard.Folders, [])

    on_exit(fn ->
      Application.put_env(:homeyard, Homeyard.Folders, config)
      File.rm_rf!(root)
    end)

    {:ok, view, _html} = live(conn, ~p"/store/sonarr")
    view |> element(~s(button[aria-label="Pick a folder for /tv"])) |> render_click()
    assert has_element?(view, "#folder-picker", "You haven't chosen any places yet")

    view |> element("#folder-picker button", "Add a place") |> render_click()
    assert has_element?(view, "#folder-picker button[disabled]", "Add this place")
    view |> element("#folder-picker button", "Back to your places") |> render_click()
    view |> element("#folder-picker button", "Add a place") |> render_click()

    for path <- parents(shows) do
      view |> element(~s(#folder-picker button[phx-value-path="#{path}"])) |> render_click()
      assert has_element?(view, "#folder-picker-path", path)
      assert has_element?(view, "#folder-picker", "Where do you keep files for your apps?")
    end

    view |> element("#folder-picker button", "Add this place") |> render_click()
    view |> element("#folder-picker button", "Use this folder") |> render_click()
    assert has_element?(view, "#folders", shows)

    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "sonarr", :install, :ok})

    Homeyard.Folders.remove_place(shows)
    assert :ok = Apps.connect_folders("sonarr", %{"/tv" => shows})
    assert_finished({:app_finished, "sonarr", :connect, :ok})
    assert {:error, _} = Apps.connect_folders("sonarr", %{"/tv" => root})
  end

  # From the top of the machine to the folder itself
  defp parents(path) do
    ["/" | parts] = Path.split(path)
    Enum.scan(parts, "/", &Path.join(&2, &1))
  end

  test "picks the folder for an app's own files, and moves them later", %{conn: conn} do
    [root] = Application.fetch_env!(:homeyard, Homeyard.Folders)[:roots]
    photos = Path.join(root, "Photos")
    File.mkdir_p!(photos)
    on_exit(fn -> File.rm_rf!(root) end)

    {:ok, view, _html} = live(conn, ~p"/store/photos")
    assert has_element?(view, "#folders", "Your photos")
    assert has_element?(view, "#folders", "Kept by Docker")

    view |> element(~s(button[aria-label="Pick a folder for /data"])) |> render_click()
    view |> element("#folder-picker button", root) |> render_click()
    view |> element("#folder-picker button", "Photos") |> render_click()
    view |> element("#folder-picker button", "Use this folder") |> render_click()
    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "photos", :install, :ok})

    view = open_installed(view, conn, "photos")
    assert has_element?(view, "#folders", photos)
    refute has_element?(view, ~s(button[aria-label="Pick a folder for /data"]))
    refute has_element?(view, ~s(button[aria-label="Disconnect /data"]))
    assert has_element?(view, ~s(button[aria-label="Pick a folder for /extra"]))

    # Nothing happens before it is confirmed
    other = Path.join(root, "Other")
    File.mkdir_p!(other)
    view |> element(~s(button[aria-label="Move the files of /data"])) |> render_click()
    view |> element("#folder-picker button", "Back") |> render_click()
    view |> element("#folder-picker button", "Other") |> render_click()
    view |> element("#folder-picker button", "Use this folder") |> render_click()
    assert has_element?(view, "#confirm-move", other)
    refute has_element?(view, "button", "Save and restart The photo app")
    view |> element("#confirm-move button", "Cancel") |> render_click()
    refute has_element?(view, "#confirm-move")

    send(view.pid, {:folder_picked, "/data", other})
    File.write!(Path.join(other, "file"), "")
    view |> element("#confirm-move button", "Stop and move") |> render_click()
    assert render(view) =~ "Pick an empty folder"

    # It is there again for the data that was kept
    view |> element("button", "Uninstall") |> render_click()
    view |> element("button", "Uninstall and keep data") |> render_click()
    assert_finished({:app_finished, "photos", :uninstall, :ok})
    assert_redirect(view, ~p"/store/photos", 5_000)
    {:ok, view, _html} = live(conn, ~p"/store/photos")
    assert has_element?(view, "#folders", "Its files from before are in #{photos}")
    assert has_element?(view, ~s(button[aria-label="Disconnect /data"]))
  end

  test "offers the widget of an app that is installed", %{conn: conn} do
    dir = Application.fetch_env!(:homeyard, Apps)[:data_dir] <> "-widgets"
    source = Application.app_dir(:homeyard, "priv/widgets/immich")
    File.mkdir_p!(dir)
    File.cp_r!(source, Path.join(dir, "immich"))
    file = Path.join(dir, "immich/widget.yml")
    File.write!(file, String.replace(File.read!(file), "apps: [immich]", "apps: [working]"))
    Application.put_env(:homeyard, :widgets_dir, dir)

    on_exit(fn ->
      Application.delete_env(:homeyard, :widgets_dir)
      File.rm_rf!(dir)
    end)

    {:ok, view, _html} = live(conn, ~p"/store/working")
    refute has_element?(view, "#widgets")
    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "working", :install, :ok})

    view = open_installed(view, conn, "working")
    view |> element("#widgets button", "Add widget") |> render_click()
    refute has_element?(view, "#widget-form button", "Back")

    # Nothing answers there
    settings = %{settings: %{url: "http://127.0.0.1:1"}, secret: %{key: "key"}}
    view |> form("#widget-form-form", settings) |> render_submit()
    render_async(view)
    view |> form("#widget-form-form") |> render_submit()

    assert has_element?(view, "#widgets", "Immich is on your home screen")
    refute has_element?(view, "#widgets button", "Add widget")
    [widget] = Homeyard.Widgets.list()
    assert widget.id in Homeyard.Home.layout().side
  end

  test "updates apps", %{conn: conn} do
    data_dir = Application.fetch_env!(:homeyard, Apps)[:data_dir]

    # Updating makes a backup, of an app without volumes or containers
    backups_dir = Application.fetch_env!(:homeyard, Apps)[:backups_dir]
    File.rm_rf!(backups_dir)
    on_exit(fn -> File.rm_rf!(backups_dir) end)

    Homeyard.FakeDocker.start(fn
      "GET", "/volumes" <> _ -> {200, %{Volumes: []}}
      "GET", "/containers/json" <> _ -> {200, []}
    end)

    for id <- ["working", "sonarr"] do
      :ok = Apps.install(id)
      assert_finished({:app_finished, ^id, :install, :ok})
    end

    make_older = fn id ->
      manifest = Path.join([data_dir, id, "app.yml"])
      version = Enum.find(Apps.list_installed(), &(&1.id == id)).version
      File.write!(manifest, manifest |> File.read!() |> String.replace(version, "0.9"))
    end

    Enum.each(["working", "sonarr"], make_older)

    {:ok, view, _html} = live(conn, ~p"/store")
    assert has_element?(view, "#updates", "2 updates available")
    assert has_element?(view, "#app-working", "Update available")
    assert has_element?(view, ~s(#app-working[href="/manage/working"]))
    view |> element("button", "Update all") |> render_click()
    assert_finished({:app_finished, "working", :update, :ok})
    assert_finished({:app_finished, "sonarr", :update, :ok})
    refute has_element?(view, "#updates")

    make_older.("working")
    {:ok, view, _html} = live(conn, ~p"/manage/working")
    view |> element("#update button:not([phx-value-backup])", "Update") |> render_click()
    assert_finished({:app_finished, "working", :update, :ok})
    refute has_element?(view, "#update")
  end

  test "says in the list why an installed app couldn't be updated", %{conn: conn} do
    :ok = Apps.install("working")
    assert_finished({:app_finished, "working", :install, :ok})
    {:ok, view, _html} = live(conn, ~p"/store")
    send(view.pid, {:app_finished, "working", :update, {:error, "the disk is full"}})
    assert has_element?(view, "main [role=alert]", "Something went wrong with The working app")
    assert has_element?(view, "main [role=alert]", "the disk is full")
  end

  test "goes to the store for an unknown app", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/store"}}} = live(conn, ~p"/store/unknown")
  end

  test "backs up an app, and restores it after it was uninstalled", %{conn: conn} do
    dir = Application.fetch_env!(:homeyard, Apps)[:backups_dir]
    File.rm_rf!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    # An app without volumes or containers
    Homeyard.FakeDocker.start(fn
      "GET", "/volumes" <> _ -> {200, %{Volumes: []}}
      "GET", "/containers/json" <> _ -> {200, []}
    end)

    {:ok, view, _html} = live(conn, ~p"/store/working")
    refute has_element?(view, "#backups")
    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "working", :install, :ok})

    view = open_installed(view, conn, "working")
    view |> element("button", "Backups") |> render_click()
    view |> element("button", "Back up now") |> render_click()
    assert_finished({:app_finished, "working", :backup, :ok})
    assert has_element?(view, "#backups li", "Version 1.0, less than 1 MB")

    :ok = Apps.uninstall("working", delete_data: true)
    assert_finished({:app_finished, "working", :uninstall, :ok})
    assert_redirect(view, ~p"/store/working", 5_000)
    {:ok, view, _html} = live(conn, ~p"/store/working")
    view |> element("#backups button", "Restore") |> render_click()
    assert has_element?(view, "#backups li", "is installed again")
    view |> element("button", "Restore this backup") |> render_click()
    assert_finished({:app_finished, "working", :restore, :ok})
    view = open_installed(view, conn, "working")
    assert has_element?(view, "button", "Uninstall")

    view |> element("button", "Backups") |> render_click()
    view |> element("#backups button", "Delete") |> render_click()
    refute has_element?(view, "#backups li")
  end

  test "sets the port of an app", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/store/working")
    view |> form("#port-form", %{port: "41070"}) |> render_change()
    view |> element("button", "Install") |> render_click()
    assert_finished({:app_finished, "working", :install, :ok})

    view = open_installed(view, conn, "working")
    assert view |> element("#port-input") |> render() =~ ~s(value="41070")
    refute has_element?(view, "#port-form button")

    view |> form("#port-form", %{port: "41071"}) |> render_change()
    view |> form("#port-form", %{port: "41071"}) |> render_submit()
    assert_finished({:app_finished, "working", :port, :ok})
    render(view)
    refute has_element?(view, "#port-form button")
    assert [app] = Homeyard.Apps.list_installed()
    assert Homeyard.Apps.port(app) == "41071"
  end
end
