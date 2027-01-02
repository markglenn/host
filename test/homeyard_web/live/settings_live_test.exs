defmodule HomeyardWeb.SettingsLiveTest do
  use HomeyardWeb.ConnCase

  import Phoenix.LiveViewTest

  test "changes the theme of every open page", %{conn: conn} do
    {:ok, home, html} = live(conn, ~p"/")
    assert html =~ "--backdrop: 10 20 32;"

    {:ok, view, _html} = live(conn, ~p"/settings")
    assert has_element?(view, ~s(nav a[aria-current="page"]), "Settings")
    assert has_element?(view, ~s(#theme-dusk[aria-pressed="true"]), "In use")

    view |> element("#theme-daylight") |> render_click()

    assert_push_event(home, "theme", %{css: ":root { color-scheme: light;" <> _})
    assert_push_event(view, "theme", %{css: _})
    assert has_element?(view, ~s(#theme-daylight[aria-pressed="true"]), "In use")
    assert has_element?(view, ~s(#theme-dusk[aria-pressed="false"]))

    # And of those that are opened later
    html = conn |> get(~p"/store") |> html_response(200)
    assert html =~ ":root { color-scheme: light;"
    assert html =~ "url(/themes/daylight/wallpaper.jpg)"
  end

  test "serves the wallpapers", %{conn: conn} do
    for theme <- Homeyard.Themes.list() do
      conn = get(conn, "/themes/#{theme.id}/#{theme.wallpaper}")
      assert response(conn, 200)
      assert response_content_type(conn, :jpg)
    end
  end

  test "has a section for everything in the side bar", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings")

    for section <- [
          "Clock",
          "Folders",
          "HTTPS",
          "App access",
          "Alerts",
          "Login",
          "About",
          "Theme"
        ] do
      view |> element("main nav a", section) |> render_click()
      assert has_element?(view, ~s(main nav a[aria-current="page"]), section)
      assert has_element?(view, "main h2", section)
    end

    assert {:error, {:live_redirect, %{to: "/settings"}}} = live(conn, ~p"/settings/unknown")
  end

  test "says when there is a newer Homeyard", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings/about")
    refute has_element?(view, "#update")
    view |> element("#update-check button") |> render_click()
    assert render_async(view) =~ "be reached"

    url = Homeyard.FakeService.start(fn _conn -> {200, %{tag_name: "v99.0.0"}} end)
    Application.put_env(:homeyard, Homeyard.Updates, url: url)

    # The next tests have the newest version again
    on_exit(fn ->
      Application.put_env(:homeyard, Homeyard.Updates, url: nil)
      Supervisor.terminate_child(Homeyard.Supervisor, Homeyard.Updates)
      Supervisor.restart_child(Homeyard.Supervisor, Homeyard.Updates)
    end)

    view |> element("#update-check button") |> render_click()
    render_async(view)
    assert has_element?(view, "#update", "Homeyard 99.0.0 is available")
    assert has_element?(view, "#update pre", "install.sh")
    assert has_element?(view, ~s(#update a[href$="/releases/tag/v99.0.0"]))

    assert conn |> get(~p"/") |> html_response(200) =~ "Homeyard has an update"
  end

  test "sets where alerts are sent to", %{conn: conn} do
    test = self()

    url =
      Homeyard.FakeService.start(fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:sent, Plug.Conn.get_req_header(conn, "authorization"), Jason.decode!(body)})
        {200, %{}}
      end)

    {:ok, view, _html} = live(conn, ~p"/settings/alerts")
    refute has_element?(view, "form")
    view |> element("button", "ntfy") |> render_click()
    assert has_element?(view, ~s(#alerts-url[value^="https://ntfy.sh/homeyard-"]))

    view |> form("#alerts-ntfy", %{secret_url: "ntfy.sh/topic"}) |> render_submit()
    assert has_element?(view, "#alerts-ntfy [role=alert]", "a whole address")
    refute Homeyard.Alerts.channel()

    form = %{secret_url: url <> "/topic", token: "tk_1"}
    view |> form("#alerts-ntfy", form) |> render_submit()
    assert render_async(view) =~ "The test was sent"
    assert_receive {:sent, ["Bearer tk_1"], %{"topic" => "topic"}}

    # The token isn't shown again, but it is kept
    refute render(view) =~ "tk_1"
    view |> form("#alerts-ntfy", %{secret_url: url <> "/other"}) |> render_submit()
    render_async(view)
    assert_receive {:sent, ["Bearer tk_1"], %{"topic" => "other"}}

    view |> element("button", "No messages") |> render_click()
    refute Homeyard.Alerts.channel()
  end

  test "lists problems", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings/alerts")
    assert has_element?(view, "#alerts", "There were none")

    alert = %Homeyard.Alerts.Alert{
      id: "one",
      key: "web",
      container_id: "abc",
      name: "Web",
      problem: :failed,
      exit_code: 3,
      started_at: ~U[2027-01-01 10:00:00Z]
    }

    Homeyard.Alerts.save(alert)
    assert has_element?(view, "#alert-one", "Web stopped with an error")
    assert has_element?(view, "#alert-one", "Not solved yet")
    Homeyard.Alerts.save(%{alert | ended_at: ~U[2027-01-01 10:05:00Z], works: true})
    assert has_element?(view, "#alert-one", "Works again after 5 minutes")
  end

  test "changes the clock", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings/clock")
    assert has_element?(view, ~s(button[aria-pressed="true"]), "Automatic")
    view |> element("button", "24 hours") |> render_click()
    assert has_element?(view, ~s(button[aria-pressed="true"]), "24 hours")

    {:ok, home, _html} = live(conn, ~p"/")
    assert has_element?(home, ~s(#clock[data-format="24"]))
  end

  test "changes the timezone for new apps", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings/clock")
    form = element(view, "#timezone-form")
    machine = Homeyard.Timezone.machine()
    assert Homeyard.Timezone.get() == machine
    refute has_element?(view, "#timezone option[selected]")

    render_change(form, %{timezone: "Asia/Tokyo"})
    assert has_element?(view, ~s(#timezone option[value="Asia/Tokyo"][selected]), "Tokyo")
    assert Homeyard.Timezone.get() == "Asia/Tokyo"
    assert Homeyard.Apps.suggested_variables()["TZ"] == "Asia/Tokyo"

    render_change(form, %{timezone: "Made/Up"})
    assert Homeyard.Timezone.get() == "Asia/Tokyo"

    render_change(form, %{timezone: ""})
    assert Homeyard.Timezone.get() == machine
  end

  test "adds and removes a place for folders", %{conn: conn} do
    path = Path.expand("tmp/test_settings")
    File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf!(path) end)

    {:ok, view, _html} = live(conn, ~p"/settings/folders")
    view |> element("form[phx-submit=add-place]") |> render_submit(%{path: "/etc"})
    assert has_element?(view, "main [role=alert]", "system")

    view |> element("form[phx-submit=add-place]") |> render_submit(%{path: path})
    refute has_element?(view, "main [role=alert]")
    assert has_element?(view, "#places", path)

    view |> element("#places button", "Remove") |> render_click()
    refute has_element?(view, "#places", path)

    # Starts at the top for a path that isn't there
    view |> element("form[phx-submit=add-place]") |> render_change(%{path: "/missing"})
    view |> element("button", "Browse") |> render_click()
    assert has_element?(view, "#place-picker button[disabled]", "Use this folder")
    refute has_element?(view, "#place-picker", "/etc")
    view |> element("#place-picker button", "Cancel") |> render_click()
    refute has_element?(view, "#place-picker")

    # And otherwise there, and only fills in the path
    File.mkdir_p!(Path.join(path, "Shows"))
    view |> element("form[phx-submit=add-place]") |> render_change(%{path: path})
    view |> element("button", "Browse") |> render_click()
    assert has_element?(view, "#place-picker-path", path)
    view |> element("#place-picker button", "Shows") |> render_click()
    view |> element("#place-picker button", "Use this folder") |> render_click()
    refute has_element?(view, "#place-picker")
    refute has_element?(view, "#places", path)
    assert has_element?(view, ~s(form input[value="#{path}/Shows"]))

    view |> element("form[phx-submit=add-place]") |> render_submit(%{path: path <> "/Shows"})
    assert has_element?(view, "#places", path <> "/Shows")
    assert has_element?(view, ~s(form input[name=path][value=""]))
  end

  test "chooses where files live", %{conn: conn} do
    [root] = Application.fetch_env!(:homeyard, Homeyard.Folders)[:roots]
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)

    {:ok, view, _html} = live(conn, ~p"/settings/folders")
    view |> element("#files-folder form") |> render_submit(%{path: root <> "/Files"})
    assert has_element?(view, ~s(#files-folder input[value="#{root}/Files"]))
    assert has_element?(view, "#files-folder button", "Change")
    assert File.dir?(root <> "/Files/Documents")

    # The place that it was in is gone
    config = Application.fetch_env!(:homeyard, Homeyard.Folders)
    on_exit(fn -> Application.put_env(:homeyard, Homeyard.Folders, config) end)
    Application.put_env(:homeyard, Homeyard.Folders, [])
    view |> element("#files-folder form") |> render_submit(%{path: root <> "/Files"})
    view |> element("#places button", "Remove") |> render_click()
    assert has_element?(view, "#files-folder button", "Use this folder")
  end

  test "changes who can open apps", %{conn: conn} do
    data_dir = Application.fetch_env!(:homeyard, Homeyard.Apps)[:data_dir]
    File.rm_rf!(data_dir)
    on_exit(fn -> File.rm_rf!(data_dir) end)
    Homeyard.Apps.subscribe()
    :ok = Homeyard.Apps.install("working")
    assert_finished({:app_finished, "working", :install, :ok})

    {:ok, view, _html} = live(conn, ~p"/settings/apps")
    refute has_element?(view, "#other-access")
    view |> element("button", "Every device") |> render_click()
    assert has_element?(view, "#other-access")

    view |> element("#other-access button") |> render_click()
    assert_finished({:app_finished, "working", :access, :ok})
    refute has_element?(view, "#other-access")
  end

  test "shows the version of Docker", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/settings/about")
    assert html =~ "Can&#39;t be reached"

    Homeyard.FakeDocker.start(fn "GET", _path -> {200, %{"Version" => "29.10.2"}} end)
    {:ok, _view, html} = live(conn, ~p"/settings/about")
    assert html =~ "29.10.2"
  end

  test "HTTPS shows the record to add, and what is missing", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings/https")

    view
    |> element("#https-form")
    |> render_change(%{"name" => "homeyard.example.com", "provider" => "porkbun"})

    assert has_element?(view, "#https-record", "*.homeyard.example.com")
    assert has_element?(view, "label", "Secret API key")

    view |> element("#https-form") |> render_submit(%{"name" => "host.lan"})
    assert has_element?(view, "main [role=alert]", "no public certificates for .lan")
  end

  test "HTTPS never sends the keys back", %{conn: conn} do
    Homeyard.Https.put(%Homeyard.Https{
      name: "homeyard.example.com",
      provider: "cloudflare",
      variables: %{"CF_DNS_API_TOKEN" => "very-private"}
    })

    {:ok, view, html} = live(conn, ~p"/settings/https")
    assert html =~ "https://homeyard.example.com"
    refute html =~ "very-private"

    html = view |> element("button", "Change") |> render_click()
    assert html =~ "Saved"
    refute html =~ "very-private"
  end
end
