defmodule HomeyardWeb.WelcomeLiveTest do
  # Not async, as the apps and the Docker socket are for the whole app
  use HomeyardWeb.ConnCase

  import Homeyard.ContainersFixtures
  import Phoenix.LiveViewTest

  alias Homeyard.Apps
  alias Homeyard.Bundles
  alias Homeyard.Folders

  setup do
    dir = Application.fetch_env!(:homeyard, Apps)[:data_dir]
    [root] = Application.fetch_env!(:homeyard, Folders)[:roots]
    for path <- [dir, root], do: File.rm_rf!(path)
    File.mkdir_p!(root)

    bundle = %{text: "For tests", accounts: ["working"], memory: 1, storage: 0}

    Application.put_env(:homeyard, Bundles, [
      Map.merge(bundle, %{id: "one", name: "One", apps: ["working", "other"]}),
      Map.merge(bundle, %{id: "big", name: "Big", apps: ["broken"], memory: 9000}),
      Map.merge(bundle, %{id: "gone", name: "Gone", apps: ["working", "not-there"]})
    ])

    on_exit(fn ->
      Application.delete_env(:homeyard, Bundles)
      for path <- [dir, root], do: File.rm_rf!(path)
    end)

    Apps.subscribe()
    %{root: root}
  end

  defp start_docker(address) do
    container =
      listed_container(%{
        "Labels" => %{
          "com.docker.compose.project" => "homeyard-working",
          "com.docker.compose.service" => "server"
        },
        "Ports" => [
          %{"IP" => address, "PrivatePort" => 80, "PublicPort" => 8080, "Type" => "tcp"}
        ]
      })

    Homeyard.FakeDocker.start(fn
      "GET", "/containers/json" <> _ -> {200, [container]}
      _, _ -> {404, %{"message" => "Not found"}}
    end)
  end

  test "asks three questions, and leads to the account of an app", %{conn: conn, root: root} do
    start_docker("0.0.0.0")
    {:ok, view, _html} = live(conn, ~p"/welcome")
    view |> element("button", "Every device on my network") |> render_click()
    assert_patch(view, ~p"/welcome/files")
    assert Apps.access() == "0.0.0.0"

    view |> element("#files-folder form") |> render_submit(%{path: root <> "/Files"})
    assert_patch(view, ~p"/welcome/apps")
    assert Folders.files() == root <> "/Files"

    # One of its apps isn't in the catalog
    refute has_element?(view, "#bundles", "Gone")
    assert has_element?(view, "#bundles label", "9000 GB of memory")
    assert has_element?(view, "#bundles button[disabled]", "Install")

    view |> form("#bundles", %{bundles: ["one"]}) |> render_change()
    view |> form("#bundles", %{bundles: ["one"]}) |> render_submit()
    assert_patch(view, ~p"/welcome/finish")
    assert_receive {:app_finished, "working", :install, :ok}, 5_000
    assert_finished({:app_finished, "other", :install, :ok})

    assert has_element?(
             view,
             ~s(#welcome-working a[href="http://www.example.com:8080"]),
             "Create your account"
           )

    assert has_element?(view, ~s(#welcome-other a[href="/manage/other"]), "its page")

    # It is the same when it is opened again
    {:ok, view, _html} = live(conn, ~p"/welcome/finish")
    assert has_element?(view, "#welcome-working", "is installed")

    {:ok, view, _html} = live(conn, ~p"/welcome/apps")
    refute has_element?(view, "#bundles", "One")
    assert has_element?(view, "#bundles", "Big")
  end

  test "can be skipped", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/welcome")
    assert has_element?(view, ~s(#welcome svg[aria-label="Homeyard"]))
    assert has_element?(view, ~s(footer a[href="https://homeyardapp.com"]))
    assert has_element?(view, ~s(footer a[href="https://github.com/homeyardapp/homeyard"]))
    refute has_element?(view, "nav.dock")

    view |> element("#welcome a", "Skip") |> render_click()
    assert_patch(view, ~p"/welcome/files")
    view |> element("#welcome a", "Skip") |> render_click()
    assert_patch(view, ~p"/welcome/apps")
    view |> element("#welcome a", "Skip") |> render_click()
    assert_redirect(view, ~p"/")
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "nav.dock")

    # So it is still asked on the home screen
    refute Apps.access_chosen?()
    assert Folders.files() == nil

    assert {:error, {:live_redirect, %{to: "/welcome"}}} = live(conn, ~p"/welcome/other")
  end

  test "says why an app can't be opened or installed", %{conn: conn} do
    start_docker("127.0.0.1")
    {:ok, view, _html} = live(conn, ~p"/welcome/apps")
    view |> form("#bundles", %{bundles: ["one", "big"]}) |> render_submit()
    assert_receive {:app_finished, "working", :install, :ok}, 5_000
    assert_receive {:app_finished, "other", :install, :ok}, 5_000
    assert_finished({:app_finished, "broken", :install, {:error, _}})

    assert has_element?(view, "#welcome-working", "only opens on the server itself")
    refute has_element?(view, "#welcome-working a", "Create your account")
    assert has_element?(view, "#welcome-broken [role=alert]", "pull access denied")

    view |> element("#welcome-broken button", "Try again") |> render_click()
    assert_finished({:app_finished, "broken", :install, {:error, _}})
    assert has_element?(view, "#welcome-broken [role=alert]", "pull access denied")
  end
end
