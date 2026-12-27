defmodule HostWeb.TerminalSessionChannelTest do
  # Not async, as the Docker socket is replaced for the whole app
  use HostWeb.ChannelCase

  alias HostWeb.TerminalSessionChannel
  alias HostWeb.UserSocket

  @switching "HTTP/1.1 101 UPGRADED\r\nConnection: Upgrade\r\nUpgrade: tcp\r\n\r\n"

  # Runs a Docker that sends each request to the test, which then responds to it
  setup do
    path = Path.join(System.tmp_dir!(), "host-#{System.unique_integer([:positive])}.sock")
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ifaddr: {:local, path}])
    test = self()
    start_supervised!({Task, fn -> accept(listener, test) end})

    no_docker = Application.fetch_env!(:host, :docker_socket)
    Application.put_env(:host, :docker_socket, path)

    on_exit(fn ->
      Application.put_env(:host, :docker_socket, no_docker)
      File.rm(path)
    end)

    :ok
  end

  defp accept(listener, test) do
    {:ok, conn} = :gen_tcp.accept(listener)
    pid = spawn_link(fn -> receive(do: (:start -> serve(conn, "", test))) end)
    :ok = :gen_tcp.controlling_process(conn, pid)
    send(pid, :start)
    accept(listener, test)
  end

  defp serve(conn, buffer, test) do
    with [headers, body] <- String.split(buffer, "\r\n\r\n", parts: 2),
         [_, length] = Regex.run(~r/content-length: (\d+)/i, headers),
         length = String.to_integer(length),
         <<body::binary-size(^length), rest::binary>> <- body do
      ["POST", path | _] = String.split(headers, " ")
      # What follows this request is the input of the shell, which the test reads
      shell? = path == "/exec/shell/start"
      if shell?, do: :ok = :gen_tcp.controlling_process(conn, test)

      send(test, {:docker, path, Jason.decode!(body), conn})
      unless shell?, do: serve(conn, rest, test)
    else
      _ ->
        case :gen_tcp.recv(conn, 0) do
          {:ok, data} -> serve(conn, buffer <> data, test)
          {:error, _} -> :ok
        end
    end
  end

  defp respond(conn, status, body \\ nil) do
    body = if body, do: Jason.encode!(body), else: ""

    :gen_tcp.send(
      conn,
      "HTTP/1.1 #{status} Status\r\ncontent-type: application/json\r\n" <>
        "content-length: #{byte_size(body)}\r\n\r\n#{body}"
    )
  end

  # Joining waits for Docker, so it is done in another process
  defp join_shell do
    socket = socket(UserSocket)

    Task.async(fn ->
      join(socket, TerminalSessionChannel, "terminal:shell:1", %{
        "container_id" => "gitea",
        "cols" => 100,
        "rows" => 30
      })
    end)
  end

  defp open_shell(output \\ "") do
    task = join_shell()
    assert_receive {:docker, "/containers/gitea/exec", create, conn}, 2_000
    respond(conn, 201, %{"Id" => "shell"})
    assert_receive {:docker, "/exec/shell/start", %{"Tty" => true}, shell}, 2_000
    :gen_tcp.send(shell, @switching <> output)
    {:ok, _, socket} = Task.await(task)

    %{socket: socket, shell: shell, create: create}
  end

  test "starts a shell with the size of the terminal" do
    %{create: create} = open_shell()

    assert %{"Tty" => true, "ConsoleSize" => [30, 100]} = create
  end

  test "sends output, including what arrives with the headers" do
    %{shell: shell} = open_shell("first")
    assert_push "read", {:binary, "first"}

    # Half of a character
    :gen_tcp.send(shell, <<0xC3>>)
    assert_push "read", {:binary, <<0xC3>>}
  end

  test "sends input to the shell" do
    %{socket: socket, shell: shell} = open_shell()

    push(socket, "write", %{"data" => "ls\r"})
    assert {:ok, "ls\r"} = :gen_tcp.recv(shell, 0, 2_000)
  end

  test "resizes the shell" do
    %{socket: socket} = open_shell()

    push(socket, "resize", %{"cols" => 120, "rows" => 40})
    assert_receive {:docker, "/exec/shell/resize?w=120&h=40", _, conn}, 2_000
    respond(conn, 200)

    push(socket, "resize", %{"cols" => 0, "rows" => "a"})
    refute_receive {:docker, _, _, _}, 100
  end

  test "ends the shell when the browser leaves" do
    %{socket: socket, create: %{"Cmd" => create}} = open_shell()
    "host-shell-" <> shell_id = List.last(create)

    Process.unlink(socket.channel_pid)
    leave(socket)

    assert_receive {:docker, "/containers/gitea/exec", %{"Cmd" => cmd}, conn}, 2_000
    assert List.last(cmd) == shell_id
    respond(conn, 201, %{"Id" => "hangup"})
    assert_receive {:docker, "/exec/hangup/start", %{"Detach" => true}, conn}, 2_000
    respond(conn, 200)
  end

  test "closes when the shell ends, with nothing left to end" do
    %{socket: socket, shell: shell} = open_shell()
    ref = Process.monitor(socket.channel_pid)

    :gen_tcp.close(shell)

    assert_push "closed", %{}
    assert_receive {:DOWN, ^ref, :process, _, :normal}, 2_000
    refute_receive {:docker, _, _, _}, 100
  end

  test "gives the reason when the container is not running" do
    task = join_shell()
    assert_receive {:docker, "/containers/gitea/exec", _, conn}, 2_000
    respond(conn, 409, %{"message" => "container gitea is not running"})

    assert {:error, %{reason: "container gitea is not running"}} = Task.await(task)
  end

  test "gives the reason when the shell does not start" do
    task = join_shell()
    assert_receive {:docker, "/containers/gitea/exec", _, conn}, 2_000
    respond(conn, 201, %{"Id" => "shell"})
    assert_receive {:docker, "/exec/shell/start", _, conn}, 2_000
    respond(conn, 409, %{"message" => "container gitea is paused"})

    assert {:error, %{reason: "container gitea is paused"}} = Task.await(task)
  end

  test "gives a reason when Docker is not running" do
    Application.put_env(:host, :docker_socket, "/nonexistent/docker.sock")

    assert {:error, %{reason: "Could not connect to Docker"}} = Task.await(join_shell())
  end

  describe "connecting" do
    test "needs a token from a page" do
      token = Phoenix.Token.sign(HostWeb.Endpoint, "user socket", nil)

      assert {:ok, _} = connect(UserSocket, %{"token" => token})
      assert :error = connect(UserSocket, %{"token" => "made up"})
      assert :error = connect(UserSocket, %{})
    end
  end
end
