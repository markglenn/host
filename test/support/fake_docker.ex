defmodule Homeyard.FakeDocker do
  @moduledoc """
  A Docker for tests that aren't async, as it is used by the whole app.

  The function gets the method and path of a request, and returns the status and
  body of the response, which is `{:raw, body}` when it isn't JSON. The test also
  receives `{:docker, method, path}`, and `{:docker_upload, path, body}` for a file.
  """
  import ExUnit.Callbacks

  @spec start((String.t(), String.t() -> {pos_integer(), any()})) :: :ok
  def start(respond) do
    path =
      Path.join(
        System.tmp_dir!(),
        "homeyard-#{System.pid()}-#{System.unique_integer([:positive])}.sock"
      )

    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ifaddr: {:local, path}])
    test = self()
    start_supervised!({Task, fn -> accept(listener, respond, test) end})

    no_docker = Application.fetch_env!(:homeyard, :docker_socket)
    Application.put_env(:homeyard, :docker_socket, path)

    on_exit(fn ->
      Application.put_env(:homeyard, :docker_socket, no_docker)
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

  # Requests are small enough to arrive in one piece, except for uploads
  defp serve(conn, respond, test) do
    with {:ok, request} <- :gen_tcp.recv(conn, 0) do
      [method, path | _] = String.split(request, " ")
      send(test, {:docker, method, path})
      if method == "PUT", do: send(test, {:docker_upload, path, upload(conn, request)})

      {status, body} = respond.(method, path)

      body =
        case body do
          "" -> ""
          {:raw, body} -> body
          body -> Jason.encode!(body)
        end

      :gen_tcp.send(
        conn,
        "HTTP/1.1 #{status} Status\r\ncontent-type: application/json\r\n" <>
          "content-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n#{body}"
      )

      :gen_tcp.close(conn)
    end
  end

  defp upload(conn, request) do
    if String.ends_with?(request, "\r\n0\r\n\r\n") do
      [_headers, chunks] = String.split(request, "\r\n\r\n", parts: 2)
      join_chunks(chunks)
    else
      {:ok, more} = :gen_tcp.recv(conn, 0)
      upload(conn, request <> more)
    end
  end

  defp join_chunks(chunks) do
    [size, rest] = String.split(chunks, "\r\n", parts: 2)

    case String.to_integer(size, 16) do
      0 ->
        ""

      size ->
        <<chunk::binary-size(^size), "\r\n", rest::binary>> = rest
        chunk <> join_chunks(rest)
    end
  end
end
