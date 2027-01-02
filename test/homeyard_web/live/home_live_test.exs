defmodule HomeyardWeb.HomeLiveTest do
  use HomeyardWeb.ConnCase

  import Phoenix.LiveViewTest

  # These also pass without Docker, the pages then say it can't be reached

  test "shows the home page", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/")

    assert html =~ "Needs attention"
    assert has_element?(view, ~s(nav a[aria-current="page"]), "Home")
  end

  test "shows the apps, also with an unknown container in the URL", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/manage")
    assert has_element?(view, ~s(nav a[aria-current="page"]), "Manage")

    assert has_element?(view, "h1", "Manage")
    assert view |> element("button", "Not running") |> render_click() =~ "Not running"

    assert {:ok, _view, _html} = live(conn, ~p"/manage/unknown")
  end

  describe "who can open apps" do
    test "is asked once, when Homeyard is opened from another device", %{conn: conn} do
      {:ok, view, _html} = live(%{conn | host: "localhost"}, ~p"/")
      refute has_element?(view, "#access-question")

      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#access-question button", "Only the server") |> render_click()
      refute has_element?(view, "#access-question")
      assert Homeyard.Apps.access() == "127.0.0.1"

      {:ok, view, _html} = live(conn, ~p"/")
      refute has_element?(view, "#access-question")
    end

    test "can be changed for all apps", %{conn: conn} do
      data_dir = Application.fetch_env!(:homeyard, Homeyard.Apps)[:data_dir]
      File.rm_rf!(data_dir)
      on_exit(fn -> File.rm_rf!(data_dir) end)
      Homeyard.Apps.subscribe()
      :ok = Homeyard.Apps.install("working")
      assert_finished({:app_finished, "working", :install, :ok})

      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#access-question button", "Allow my network") |> render_click()
      assert_redirect(view, ~p"/settings/apps")
      assert_finished({:app_finished, "working", :access, :ok})
      assert Homeyard.Apps.access() == "0.0.0.0"
      assert Homeyard.Apps.list_other_access() == []
    end

    test "is said for an app that can't be opened here", %{conn: conn} do
      import Homeyard.ContainersFixtures

      port = %{"IP" => "127.0.0.1", "PrivatePort" => 80, "PublicPort" => 8080, "Type" => "tcp"}

      Homeyard.FakeDocker.start(fn
        "GET", "/containers/json" <> _ -> {200, [listed_container(%{"Ports" => [port]})]}
        _, _ -> {404, %{"message" => "Not found"}}
      end)

      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("button#app-abc") |> render_click()
      assert has_element?(view, "[role=status]", "web only opens on the server itself")
      assert has_element?(view, ~s([role=status] a[href="/manage/abc"]), "Change")
    end
  end

  describe "editing" do
    defp widgets(view, area) do
      view
      |> element("#area-#{area}")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[data-widget]")
      |> LazyHTML.attribute("data-widget")
    end

    test "moves, removes and adds widgets on every open page", %{conn: conn} do
      {:ok, other, _html} = live(conn, ~p"/")
      {:ok, view, _html} = live(conn, ~p"/")
      refute has_element?(view, ~s([aria-label="Remove Clock"]))
      view |> element("button", "Edit") |> render_click()

      # What the script sends after dragging
      view |> element("#area-main") |> render_hook("move", %{id: "cpu", area: "main", index: 0})
      assert widgets(view, "main") == ["cpu", "clock", "apps"]
      assert has_element?(view, "[role=status]", "CPU moved")

      view |> element(~s([aria-label="Move CPU down"])) |> render_click()
      assert_push_event(view, "focus-widget", %{id: "cpu", direction: :down})
      assert widgets(view, "main") == ["clock", "cpu", "apps"]

      view |> element(~s([aria-label="Remove Storage"])) |> render_click()
      assert widgets(view, "side") == ["memory", "attention"]
      assert widgets(other, "main") == ["clock", "cpu", "apps"]
      assert widgets(other, "side") == ["memory", "attention"]

      view |> element(~s([aria-label="Add Storage"])) |> render_click()
      assert widgets(view, "side") == ["memory", "attention", "storage"]

      view |> element("button", "Reset") |> render_click()
      assert widgets(view, "main") == ["clock", "apps"]

      view |> element("button", "Done") |> render_click()
      refute has_element?(view, ~s([aria-label="Remove Clock"]))
    end

    test "can remove everything", %{conn: conn} do
      for id <- ~w(clock apps storage cpu memory attention), do: Homeyard.Home.remove(id)
      {:ok, view, html} = live(conn, ~p"/")
      assert html =~ "There are no widgets here"
      refute has_element?(view, "[data-area]")

      view |> element("button", "Edit") |> render_click()
      assert has_element?(view, "#area-side")
      view |> element(~s([aria-label="Add Apps"])) |> render_click()
      view |> element("button", "Done") |> render_click()
      assert widgets(view, "main") == ["apps"]
    end

    test "keeps widgets in place while they may be dragged", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("button", "Edit") |> render_click()
      before = render(view)

      send(view.pid, :refresh)
      send(view.pid, :containers_refresh)
      send(view.pid, {:container_status_update, {"abc", :running}})
      assert render(view) == before
    end
  end

  describe "editing apps" do
    defp app(id, name, status \\ "Up 1 hour") do
      %{
        "Id" => id,
        "Names" => ["/#{name}"],
        "Image" => name,
        "State" => if(status =~ "Up", do: "running", else: "exited"),
        "Status" => status,
        "Ports" => [],
        "Labels" => %{}
      }
    end

    defp apps(view, attribute \\ "id") do
      view
      |> element("#widget-apps")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[id^=app-], [data-app]")
      |> LazyHTML.attribute(attribute)
    end

    test "changes the order and hides them on every open page", %{conn: conn} do
      Homeyard.FakeDocker.start(fn "GET", "/containers/json" <> _ ->
        {200, [app("1", "alpha"), app("2", "beta"), app("3", "gamma", "Exited (1) 2 hours ago")]}
      end)

      {:ok, other, _html} = live(conn, ~p"/")
      {:ok, view, _html} = live(conn, ~p"/")
      assert apps(view) == ~w(app-1 app-2 app-3)

      view |> element("button", "Edit") |> render_click()
      # What the script sends after dragging
      view |> element("#home-apps") |> render_hook("move-app", %{key: "gamma", index: 0})
      assert apps(view, "data-app") == ~w(gamma alpha beta)
      assert has_element?(view, "[role=status]", "gamma moved")

      view |> element(~s([aria-label="Move gamma right"])) |> render_click()
      assert_push_event(view, "focus-app", %{key: "gamma", direction: :right})
      assert apps(other) == ~w(app-1 app-3 app-2)

      view |> element(~s([aria-label="Hide gamma"])) |> render_click()
      assert apps(view, "data-app") == ~w(alpha beta)
      assert apps(other) == ~w(app-1 app-2)

      # Its problem is still there to see
      assert has_element?(other, "#widget-attention", "gamma")

      for name <- ~w(alpha beta),
          do: view |> element(~s([aria-label="Hide #{name}"])) |> render_click()

      assert has_element?(other, "#widget-apps", "All apps are hidden")

      view |> element(~s([aria-label="Show gamma"])) |> render_click()
      assert apps(other) == ~w(app-3)

      # Such as from a page that is out of date
      render_hook(view, "hide-app", %{key: "unknown"})
      assert Homeyard.Home.Apps.get().hidden == ~w(alpha beta)

      view |> element("button", "Reset") |> render_click()
      assert apps(other) == ~w(app-1 app-2 app-3)
    end
  end

  describe "widgets with data from elsewhere" do
    @stats %{"num_blocked_filtering" => 12_345, "num_dns_queries" => 99_000}

    defp open_form(view, name) do
      view |> element("button", "Edit") |> render_click()
      view |> element("button", "New widget") |> render_click()
      view |> element("#widget-form button[phx-value-kind=#{name}]") |> render_click()
    end

    defp submit(view), do: view |> element("#widget-form-form") |> render_submit()

    test "can be added, changed and deleted", %{conn: conn} do
      url = Homeyard.FakeService.start(fn _ -> {200, @stats} end)
      {:ok, other, _html} = live(conn, ~p"/")
      {:ok, view, _html} = live(conn, ~p"/")

      open_form(view, "adguard-home")
      form = %{title: "Ads", settings: %{url: url, user: "me"}, secret: %{password: "hunter2"}}
      html = view |> form("#widget-form-form", form) |> render_change()
      assert html =~ "Homeyard will contact"
      assert has_element?(view, "#widget-form .font-mono", url)

      submit(view)
      assert render_async(view) =~ "It works"
      assert has_element?(view, "#widget-form section", "12,345")
      submit(view)
      refute has_element?(view, "#widget-form")
      assert has_element?(view, "[role=status]", "Ads added")
      assert "w-" <> _ = id = view |> widgets("side") |> List.last()

      for page <- [view, other] do
        assert has_element?(page, "#widget-#{id} h2", "Ads")
        assert has_element?(page, "#widget-#{id}", "12,345")
        assert has_element?(page, "#widget-#{id}", "blocked · 99,000 requests")
      end

      # The password stays on the server
      html = view |> element(~s([aria-label="Change Ads"])) |> render_click()
      refute html =~ "hunter2"
      view |> form("#widget-form-form", title: "Adverts") |> render_change()
      submit(view)
      render_async(view)
      submit(view)
      assert has_element?(view, "#widget-#{id} h2", "Adverts")
      assert Homeyard.Widgets.get(id).settings["password"] == "hunter2"

      # Off the home screen it can be added again, without filling it in
      view |> element(~s([aria-label="Remove Adverts"])) |> render_click()
      refute has_element?(other, "#widget-#{id}")
      view |> element(~s([aria-label="Add Adverts"])) |> render_click()
      assert has_element?(other, "#widget-#{id}")

      view |> element(~s([aria-label="Change Adverts"])) |> render_click()
      view |> element("#widget-form button", "Delete") |> render_click()
      assert Homeyard.Widgets.list() == []
      refute has_element?(view, "#widget-#{id}")
      refute has_element?(other, "#widget-#{id}")
      refute has_element?(view, ~s([aria-label="Add Adverts"]))
    end

    test "says which settings are optional", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      open_form(view, "pi-hole")
      assert has_element?(view, "#widget-form label", "Password (optional)")
      refute has_element?(view, "#widget-form label", "Address (optional)")
    end

    test "can be added while the service doesn't work", %{conn: conn} do
      url = Homeyard.FakeService.start(fn _ -> {401, ""} end)
      {:ok, view, _html} = live(conn, ~p"/")
      open_form(view, "adguard-home")

      submit(view)
      assert has_element?(view, "#widget-form [role=alert]", "Fill in Address")

      form = %{settings: %{url: url, user: "me"}, secret: %{password: "wrong"}}
      view |> form("#widget-form-form", form) |> render_change()
      submit(view)
      assert render_async(view) =~ "accept the login"
      assert has_element?(view, "#widget-form button", "Add anyway")

      # Something else has to be checked again
      view |> form("#widget-form-form", secret: %{password: "other"}) |> render_change()
      assert has_element?(view, "#widget-form button", "Check")
      submit(view)
      render_async(view)
      submit(view)
      assert has_element?(view, "[data-widget^=w-]", "accept the login")
    end
  end

  test "draws progress, graphs and lists" do
    value = %{raw: 5, format: :plain, decimals: 0, before: "", after: "°"}
    base = %{value: value, label: "Now", detail: nil}

    card = fn shown ->
      render_component(&HomeyardWeb.Widgets.Custom.card/1,
        title: "T",
        shown: Map.merge(base, shown)
      )
    end

    html = card.(%{type: :progress, percent: 25.0, max: %{value | raw: 20}})
    assert html =~ "width: 25.0%"
    assert html =~ "Now · 20°"

    # Also below zero, without changes, and with nothing yet
    for history <- [[-3, 4.4, 1], [-2, -2], [0], [], nil], from <- [:zero, :lowest] do
      html = card.(%{type: :graph, history: history, number: 5, from: from})
      assert html =~ "<path"
      assert html =~ "-3° to 4°" == (history == [-3, 4.4, 1])
    end

    items = [%{value: %{value | raw: "<b>"}, detail: value}]
    html = card.(%{type: :list, items: items, empty: "Nothing"})
    assert html =~ "&lt;b&gt;°"
    assert card.(%{type: :list, items: [], empty: "Nothing"}) =~ "Nothing"
  end

  test "writes numbers" do
    format = fn raw, opts ->
      %{raw: raw, format: :plain, decimals: nil, before: "", after: ""}
      |> Map.merge(Map.new(opts))
      |> HomeyardWeb.Widgets.Custom.format()
    end

    assert format.(1_234_567, []) == "1,234,567"
    assert format.(-123, []) == "-123"
    assert format.(-1234.56, []) == "-1,234.6"
    assert format.(-0.04, decimals: 2) == "-0.04"
    assert format.(7.8, decimals: 0, after: "°") == "8°"
    assert format.(5, decimals: 1) == "5.0"
    assert format.(1_500_000_000, format: :bytes) == "1.5 GB"
    assert format.("<b>", before: "a ") == "a <b>"
    assert format.(true, []) == "Yes"
  end
end
