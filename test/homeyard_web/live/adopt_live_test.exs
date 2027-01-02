defmodule HomeyardWeb.AdoptLiveTest do
  use HomeyardWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Homeyard.Apps
  alias Homeyard.Apps.Adopted
  alias Homeyard.Machine

  setup do
    dir = Application.fetch_env!(:homeyard, Apps)[:data_dir]
    root = Path.join(System.tmp_dir!(), "homeyard-adopt-#{System.unique_integer([:positive])}")
    project = Path.join(root, "shop")
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    File.mkdir_p!(project)
    file = Path.join(project, "compose.yml")
    File.write!(file, "services: {web: {image: shop}}\n")
    File.write!(Path.join(project, ".env"), "PASS=abc\n")
    File.write!(Path.join(root, "config.json"), ~s({"services": {"web": {"image": "shop"}}}))

    test = self()
    {:ok, state} = Agent.start_link(fn -> %{"State" => "running", "Status" => "Up"} end)

    Homeyard.FakeDocker.start(fn
      "GET", "/containers/json" <> _ ->
        {200, [Map.merge(container(project, file), Agent.get(state, & &1))]}

      "POST", "/images/" <> _ = path ->
        send(test, {:tagged, path})
        {201, ""}

      _method, _path ->
        {404, %{message: "not found"}}
    end)

    on_exit(fn ->
      Application.delete_env(:homeyard, Machine)
      File.rm_rf!(dir)
      File.rm_rf!(root)
    end)

    Apps.subscribe()
    %{dir: dir, root: root, project: project, compose: file, state: state}
  end

  defp container(project, file) do
    %{
      "Id" => "abc",
      "Names" => ["/shop-web-1"],
      "Image" => "shop",
      "ImageID" => "sha256:old",
      "Created" => 1,
      "Ports" => [],
      "Labels" => %{
        "com.docker.compose.project" => "shop",
        "com.docker.compose.service" => "web",
        "com.docker.compose.project.working_dir" => project,
        "com.docker.compose.project.config_files" => file
      }
    }
  end

  defp log(root), do: File.read!(Path.join(root, "shop.log"))

  test "adopts a project, and stops managing it", %{conn: conn} = context do
    {:ok, view, _html} = live(conn, ~p"/store")
    assert has_element?(view, "#adopt", "1 Compose app")

    {:ok, view, _html} = live(conn, ~p"/store/adopt")
    assert has_element?(view, "#project-shop", context.project)
    view |> element("#project-shop button") |> render_click()
    assert_redirect(view, ~p"/manage/compose-shop")

    assert [%{id: "compose-shop"}] = Apps.list_adopted()
    # Nothing that is for the apps Homeyard installed should touch it
    assert Apps.list_installed() == []

    {:ok, view, _html} = live(conn, ~p"/manage/compose-shop")
    assert has_element?(view, "h1", "Shop")
    assert has_element?(view, "button", "Logs")
    refute has_element?(view, "button", "Backups")
    refute has_element?(view, "button", "Uninstall")
    render_async(view)

    view |> element("button", "Stop managing") |> render_click()
    assert_redirect(view, ~p"/manage")
    assert Apps.list_adopted() == []
    assert Enum.sort(File.ls!(context.project)) == [".env", "compose.yml"]
    # Compose only read the files
    refute log(context.root) =~ " up "
  end

  test "edits the files where they are", %{conn: conn, compose: file} = context do
    {:ok, id} = Adopted.adopt("shop")
    {:ok, view, _html} = live(conn, ~p"/store/#{id}/files")

    view
    |> form("#files-form", %{text: %{"0" => "services: {web: {image: shop:2}}\n"}})
    |> render_submit()

    assert_finished({:app_finished, ^id, :edit, :ok})
    assert File.read!(file) == "services: {web: {image: shop:2}}\n"
    assert File.read!(Path.join(context.project, ".env")) == "PASS=abc\n"
    assert log(context.root) =~ "--project-name shop --project-directory #{context.project}"
    assert log(context.root) =~ "up --detach"
  end

  test "goes back when a container stops", %{compose: file, state: state} do
    {:ok, id} = Adopted.adopt("shop")
    [app] = Apps.list_adopted()
    {:ok, [first | _] = files} = Adopted.read_files(app)
    before = File.read!(file)

    Agent.update(state, fn _ -> %{"State" => "restarting", "Status" => "Restarting (1)"} end)
    :ok = Adopted.change(id, [%{first | text: "services: {web: {image: bad}}\n"}], files)
    assert_finished({:app_finished, ^id, :edit, {:error, message}})
    assert message =~ "went back"
    assert File.read!(file) == before
    # `shop` is the old image again
    assert_received {:tagged, "/images/sha256:old/tag?repo=shop&tag=latest"}
  end

  test "doesn't replace changes of others", %{compose: file} do
    {:ok, id} = Adopted.adopt("shop")
    {:ok, [first | _] = files} = Adopted.read_files(hd(Apps.list_adopted()))
    File.write!(file, "services: {web: {image: theirs}}\n")

    assert {:error, message} = Adopted.change(id, [%{first | text: "mine"}], files)
    assert message =~ "changed by something else"
    assert File.read!(file) =~ "theirs"

    other = [%{path: "/etc/passwd", text: "x"}]
    assert {:error, message} = Adopted.change(id, other, other)
    assert message =~ "isn't a file of this app"
  end

  test "puts files back when Homeyard was stopped halfway", %{compose: file} = context do
    {:ok, id} = Adopted.adopt("shop")
    before = File.read!(file)
    undo = %{files: [%{path: file, text: before}], start: true}
    File.write!(Path.join([context.dir, id, "undo.json"]), Jason.encode!(undo))
    File.write!(file, "half")

    ExUnit.CaptureLog.capture_log(fn ->
      Apps.resume_interrupted()
      assert_finished({:app_finished, ^id, :edit, :ok})
    end)

    assert File.read!(file) == before
    refute File.exists?(Path.join([context.dir, id, "undo.json"]))
  end

  test "can't adopt a project without its files", %{conn: conn, compose: file} do
    File.rm!(file)
    {:ok, view, _html} = live(conn, ~p"/store/adopt")
    assert has_element?(view, "#project-shop", "isn't there anymore")
    refute has_element?(view, "#project-shop button")
    assert {:error, _message} = Adopted.adopt("shop")
  end

  test "finds where paths differ" do
    assert Adopted.roots("/srv/app", "/host/srv/app") == {"/", "/host"}
    assert Adopted.roots("/mnt/tank/app", "/apps/app") == {"/mnt/tank", "/apps"}
  end
end
