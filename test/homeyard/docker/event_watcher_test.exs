defmodule Homeyard.Docker.EventWatcherTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Homeyard.Docker.EventWatcher

  setup do
    path = Path.join(System.tmp_dir!(), "homeyard-#{System.unique_integer([:positive])}.sock")
    on_exit(fn -> File.rm(path) end)
    Phoenix.PubSub.subscribe(Homeyard.PubSub, "containers:status")

    %{path: path, id: "container-#{System.unique_integer([:positive])}"}
  end

  defp listen(path) do
    File.rm(path)
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ifaddr: {:local, path}])
    listener
  end

  # Accepts the watcher's connection and responds like Docker's /events
  defp accept(listener) do
    {:ok, conn} = :gen_tcp.accept(listener, 2_000)
    {:ok, "GET /events?filters=" <> _} = :gen_tcp.recv(conn, 0, 2_000)

    :ok =
      :gen_tcp.send(
        conn,
        "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ntransfer-encoding: chunked\r\n\r\n"
      )

    conn
  end

  defp send_event(conn, action, id) do
    event = Jason.encode!(%{"Type" => "container", "Action" => action, "Actor" => %{"ID" => id}})
    size = Integer.to_string(byte_size(event), 16)
    :ok = :gen_tcp.send(conn, "#{size}\r\n#{event}\r\n")
  end

  defp start_watcher(path) do
    start_supervised!(%{
      id: :watcher,
      start: {GenServer, :start_link, [EventWatcher, %{socket: path, retry_after: 20}]}
    })
  end

  test "reconnects and asks for a refresh after Docker restarts", %{path: path, id: id} do
    capture_log(fn ->
      listener = listen(path)
      watcher = start_watcher(path)

      conn = accept(listener)
      assert_receive :containers_refresh, 2_000
      send_event(conn, "start", id)
      assert_receive {:container_status_update, {^id, :running}}, 2_000

      # Docker goes away for longer than one retry
      :gen_tcp.close(conn)
      :gen_tcp.close(listener)
      File.rm(path)
      Process.sleep(100)

      conn = path |> listen() |> accept()
      assert_receive :containers_refresh, 2_000
      send_event(conn, "die", id)
      assert_receive {:container_status_update, {^id, :exited}}, 2_000

      assert Process.alive?(watcher)
    end)
  end

  test "connects once Docker is available", %{path: path, id: id} do
    capture_log(fn ->
      start_watcher(path)
      Process.sleep(100)

      conn = path |> listen() |> accept()
      send_event(conn, "start", id)
      assert_receive {:container_status_update, {^id, :running}}, 2_000
    end)
  end
end
