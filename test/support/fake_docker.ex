defmodule Host.FakeDocker do
  @moduledoc """
  A Docker for tests that aren't async, as it is used by the whole app.

  The function gets the method and path of a request, and returns the status and
  body of the response. The test also receives `{:docker, method, path}`.
  """
  import ExUnit.Callbacks

  @spec start((String.t(), String.t() -> {pos_integer(), any()})) :: :ok
  def start(respond) do
    path = Path.join(System.tmp_dir!(), "host-#{System.unique_integer([:positive])}.sock")
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ifaddr: {:local, path}])
    test = self()
    start_supervised!({Task, fn -> accept(listener, respond, test) end})

    no_docker = Application.fetch_env!(:host, :docker_socket)
    Application.put_env(:host, :docker_socket, path)

    on_exit(fn ->
      Application.put_env(:host, :docker_socket, no_docker)
      File.rm(path)
    end)

    :ok
  end

  defp accept(listener, respond, test) do
    {:ok, conn} = :gen_tcp.accept(listener)
    pid = spawn_link(fn -> receive(do: (:start -> serve(conn, respond, test))) end)
    :ok = :gen_tcp.controlling_process(conn, pid)
    send(pid, :start)
    accept(listener, respond, test)
  end

  # Requests are small enough to arrive in one piece, and their body isn't used
  defp serve(conn, respond, test) do
    with {:ok, request} <- :gen_tcp.recv(conn, 0) do
      [method, path | _] = String.split(request, " ")
      send(test, {:docker, method, path})

      {status, body} = respond.(method, path)
      body = if body == "", do: "", else: Jason.encode!(body)

      :gen_tcp.send(
        conn,
        "HTTP/1.1 #{status} Status\r\ncontent-type: application/json\r\n" <>
          "content-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n#{body}"
      )

      :gen_tcp.close(conn)
    end
  end
end
