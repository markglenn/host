defmodule Homeyard.Apps.CatalogTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Homeyard.Apps.App
  alias Homeyard.Apps.Catalog
  alias Homeyard.FakeService

  @moduletag :tmp_dir

  @compose "services: {server: {image: x}}"

  defp manifest(id, more),
    do: ~s(id: #{id}\nname: #{id}\nversion: "1"\ntagline: x\nport: 3000\n#{more})

  defp app(id, more \\ ""),
    do: %{"apps/#{id}/app.yml" => manifest(id, more), "apps/#{id}/docker-compose.yml" => @compose}

  defp archive(files, dir) do
    path = Path.join(dir, "archive.tar.gz")

    entries =
      for {name, content} <- files,
          do: {String.to_charlist("homeyard-catalog-main/" <> name), content}

    :ok = :erl_tar.create(path, entries, [:compressed])
    File.read!(path)
  end

  # Answers with the archive in the agent, like GitHub does
  defp serve(answer) do
    test = self()

    FakeService.start(fn conn ->
      {status, body, etag} = Agent.get(answer, & &1)
      known = Plug.Conn.get_req_header(conn, "if-none-match")
      send(test, {:asked, known})
      if known == [etag], do: {304, ""}, else: {status, body, [{"etag", etag}]}
    end)
  end

  defp start(url, dir, opts \\ []) do
    opts = [name: nil, url: url, path: Path.join(dir, "cache")] ++ opts
    id = System.unique_integer()
    start_supervised!(%{id: id, start: {GenServer, :start_link, [Catalog, opts]}})
  end

  defp ids(server), do: server |> Catalog.list() |> Enum.map(& &1.id)

  defp wait_for(server, ids, tries \\ 100) do
    cond do
      ids(server) == ids -> :ok
      tries == 0 -> flunk("has #{inspect(ids(server))}")
      true -> Process.sleep(20) && wait_for(server, ids, tries - 1)
    end
  end

  # Until the refresh is done
  defp refresh(server) do
    send(server, :refresh)
    wait_idle(server)
  end

  defp wait_idle(server) do
    if :sys.get_state(server).task, do: Process.sleep(10) && wait_idle(server), else: :ok
  end

  setup %{tmp_dir: dir} do
    files = Map.merge(%{"catalog.yml" => "format: 1"}, app("one"))
    answer = start_supervised!({Agent, fn -> {200, archive(files, dir), ~s("1")} end})
    %{answer: answer, files: files, url: serve(answer)}
  end

  test "is downloaded when Homeyard starts for the first time", %{tmp_dir: dir} = context do
    server = start(context.url, dir)
    wait_for(server, ["one"])
    assert Catalog.status(server) == :ready
    assert_receive {:asked, []}

    # It is still there after a restart, and isn't asked for again so soon
    server = start(context.url, dir)
    assert ids(server) == ["one"]
    refute_receive {:asked, _}, 100

    refresh(server)
    assert_receive {:asked, [~s("1")]}
    assert ids(server) == ["one"]
  end

  # One that was kept can be dead by then, such as after the computer slept, and
  # that only shows when there is no answer for a minute
  test "uses a new connection each time" do
    test = self()

    url =
      FakeService.start(fn conn ->
        send(test, {:port, Plug.Conn.get_peer_data(conn).port})
        {304, ""}
      end)

    for _ <- 1..2, do: assert(Catalog.download(url) == :unchanged)
    assert_receive {:port, first}
    assert_receive {:port, second}
    assert first != second
  end

  test "can be refreshed right away", %{tmp_dir: dir, answer: answer} = context do
    server = start(context.url, dir)
    wait_for(server, ["one"])
    timer = :sys.get_state(server).timer
    assert Catalog.refresh(server) == {:ok, :unchanged}

    # Instead of the one that was planned, and not as well
    refute Process.read_timer(timer)
    assert Process.read_timer(:sys.get_state(server).timer) > :timer.hours(23)

    files = Map.merge(%{"catalog.yml" => "format: 1"}, app("two"))
    Agent.update(answer, fn _ -> {200, archive(files, dir), ~s("2")} end)

    # Two at the same time share a download
    :sys.suspend(server)
    tasks = for _ <- 1..2, do: Task.async(fn -> Catalog.refresh(server) end)
    Process.sleep(50)
    flush()
    :sys.resume(server)
    assert Task.await_many(tasks) == [{:ok, :changed}, {:ok, :changed}]
    assert ids(server) == ["two"]
    assert_receive {:asked, _}
    refute_receive {:asked, _}, 100

    Agent.update(answer, fn _ -> {500, "", "3"} end)

    assert capture_log(fn ->
             assert Catalog.refresh(server) == {:error, {:unexpected_status, 500}}
           end) =~ "500"

    assert ids(server) == ["two"]
    assert {:error, _} = Catalog.refresh(start(nil, dir))
  end

  defp flush do
    receive do
      {:asked, _} -> flush()
    after
      0 -> :ok
    end
  end

  test "is downloaded again after Homeyard was updated", %{tmp_dir: dir, url: url} do
    server = start(url, dir, homeyard: "0.1.0")
    wait_for(server, ["one"])
    assert_receive {:asked, []}

    # The last one is used in the meantime
    assert ids(start(nil, dir, homeyard: "0.2.0")) == ["one"]

    # All of it, even if it hasn't changed
    start(url, dir, homeyard: "0.2.0")
    assert_receive {:asked, []}
  end

  test "says when there is none yet, and tries again soon", %{tmp_dir: dir} = context do
    Agent.update(context.answer, fn _ -> {500, "", "x"} end)

    capture_log(fn ->
      server = start(context.url, dir)
      assert Catalog.status(server) in [:downloading, :failed]
      assert {:error, _} = Catalog.refresh(server)
      # It can also have started a download by itself
      wait_idle(server)
      assert Catalog.status(server) == :failed
      assert ids(server) == []
      assert Process.read_timer(:sys.get_state(server).timer) <= :timer.minutes(1)

      Agent.update(context.answer, fn _ -> {200, archive(context.files, dir), ~s("1")} end)
      assert Catalog.refresh(server) == {:ok, :changed}
      assert Catalog.status(server) == :ready
    end)
  end

  @tag :online
  test "on GitHub only has apps that this version can read", %{tmp_dir: dir} do
    assert {:ok, files, _etag} =
             Catalog.download(
               "https://codeload.github.com/homeyardapp/homeyard-catalog/tar.gz/refs/heads/main"
             )

    Catalog.write!(files, dir)
    ids = for name <- Map.keys(files), Path.basename(name) == "app.yml", do: Path.dirname(name)
    assert ids != []

    for id <- ids do
      assert {:ok, %App{} = app} = App.read(Path.join(dir, id))
      assert is_map_key(files, id <> "/docker-compose.yml")
      assert app.screenshots != []
      for %{file: file} <- app.screenshots, do: assert(is_map_key(files, "#{id}/#{file}"))
    end
  end

  test "keeps the files of the one before", %{tmp_dir: dir, answer: answer} = context do
    server = start(context.url, dir)
    wait_for(server, ["one"])
    [%{path: first}] = Catalog.list(server)

    for {id, etag} <- [{"two", "2"}, {"three", "3"}] do
      files = Map.merge(%{"catalog.yml" => "format: 1"}, app(id))
      Agent.update(answer, fn _ -> {200, archive(files, dir), etag} end)
      refresh(server)
      assert ids(server) == [id]
      assert File.exists?(first) == (id == "two")
    end

    assert length(File.ls!(Path.join(dir, "cache"))) == 3
  end

  test "keeps the last one when something is wrong", %{tmp_dir: dir, answer: answer} = context do
    server = start(context.url, dir)
    wait_for(server, ["one"])

    broken = %{"catalog.yml" => "format: 1", "apps/bad/app.yml" => "id: other"}

    for {status, body, reason} <- [
          {500, "", "500"},
          {200, "not an archive", "isn't an archive"},
          {200, archive(app("two"), dir), "no catalog.yml"},
          {200, archive(Map.put(app("two"), "catalog.yml", "format: 2"), dir), "too old"},
          {200, archive(broken, dir), "none of its apps"}
        ] do
      Agent.update(answer, fn _ -> {status, body, "new"} end)
      assert capture_log(fn -> refresh(server) end) =~ reason
      assert ids(server) == ["one"]
    end

    assert ids(start(nil, dir)) == ["one"]
  end

  test "only writes the files of apps", %{tmp_dir: dir, files: files, answer: answer, url: url} do
    more = %{
      "README.md" => "x",
      "apps/one/home.webp" => "x",
      "apps/one/run.sh" => "x",
      "apps/one/deep/app.yml" => "x",
      "apps/../../../escaped.yml" => "x",
      "apps/../escaped.yml" => "x"
    }

    Agent.update(answer, fn _ -> {200, archive(Map.merge(files, more), dir), "x"} end)
    assert {:ok, files, "x"} = Catalog.download(url)

    assert files |> Map.keys() |> Enum.sort() ==
             ["one/app.yml", "one/docker-compose.yml", "one/home.webp"]
  end

  test "shows an app that needs a newer Homeyard", %{tmp_dir: dir} do
    write = fn id, more ->
      Catalog.write!(
        %{"#{id}/app.yml" => manifest(id, more), "#{id}/docker-compose.yml" => ""},
        dir
      )
    end

    write.("new", ~s(requires_homeyard: "99.0.0"\nscreenshots: something new))
    write.("fine", ~s(requires_homeyard: "0.1.0"))
    write.("wrong", ~s(requires_homeyard: "soon"))

    assert capture_log(fn ->
             assert [%{id: "fine"} = fine, %{id: "new"} = new] = Catalog.read(dir)
             assert App.supported?(fine)
             refute App.supported?(new)
             assert App.update(%{new | version: "0"}, new) == :unsupported
           end) =~ "requires_homeyard must be a version"
  end
end
