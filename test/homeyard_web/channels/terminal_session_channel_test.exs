defmodule HomeyardWeb.TerminalSessionChannelTest do
  # Not async, as the Docker socket is replaced for the whole app
  use HomeyardWeb.ChannelCase

  alias Homeyard.Terminals
  alias HomeyardWeb.TerminalSessionChannel
  alias HomeyardWeb.UserSocket

  @switching "HTTP/1.1 101 UPGRADED\r\nConnection: Upgrade\r\nUpgrade: tcp\r\n\r\n"

  # Runs a Docker that sends each request to the test, which then responds to it
  setup do
    path =
      Path.join(
        System.tmp_dir!(),
        "homeyard-#{System.pid()}-#{System.unique_integer([:positive])}.sock"
      )

    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ifaddr: {:local, path}])
    test = self()
    start_supervised!({Task, fn -> accept(listener, test) end})

    no_docker = Application.fetch_env!(:homeyard, :docker_socket)
    Application.put_env(:homeyard, :docker_socket, path)

    on_exit(fn ->
      Application.put_env(:homeyard, :docker_socket, no_docker)
      File.rm(path)
      Application.delete_env(:homeyard, Terminals)

      # Without Docker, there is nothing left to end them with
      for {_, pid, _, _} <- DynamicSupervisor.which_children(Terminals.Supervisor),
          do: DynamicSupervisor.terminate_child(Terminals.Supervisor, pid)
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
  defp join_shell(params \\ %{}) do
    socket = socket(UserSocket)
    params = Map.merge(%{"container_id" => "gitea", "cols" => 100, "rows" => 30}, params)
    Task.async(fn -> join(socket, TerminalSessionChannel, "terminal:shell:1", params) end)
  end

  defp leave_shell(socket) do
    Process.unlink(socket.channel_pid)
    ref = Process.monitor(socket.channel_pid)
    leave(socket)
    assert_receive {:DOWN, ^ref, :process, _, _}, 2_000
  end

  # Answers what ends a shell, and returns which one that is
  defp assert_ended do
    assert_receive {:docker, "/containers/gitea/exec", %{"Cmd" => cmd}, conn}, 2_000
    respond(conn, 201, %{"Id" => "hangup"})
    assert_receive {:docker, "/exec/hangup/start", %{"Detach" => true}, conn}, 2_000
    respond(conn, 200)
    List.last(cmd)
  end

  defp wait_until(fun, tries \\ 100) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("This took too long")
      true -> Process.sleep(10) && wait_until(fun, tries - 1)
    end
  end

  defp open_shell(output \\ "", params \\ %{}) do
    task = join_shell(params)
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

  test "knows its tab, and whether it was used" do
    %{socket: socket} = open_shell("", %{"tab" => "7", "direction" => "column"})
    assert [%{place: %{tab: "7", direction: :column}, used: false}] = Terminals.list()

    push(socket, "write", %{"data" => "ls"})
    Terminals.place("1", %{tab: "8", direction: :row})
    wait_until(fn -> match?([%{place: %{tab: "8"}, used: true}], Terminals.list()) end)
  end

  test "gets a tab of its own, after the others, when it has none" do
    earlier = Terminals.new_place().tab
    open_shell("", %{"tab" => "", "direction" => "up"})
    assert [%{place: %{tab: tab, direction: :row}}] = Terminals.list()
    assert tab > earlier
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

  test "keeps the shell when the browser leaves, and shows its output again" do
    %{socket: socket, shell: shell} = open_shell("first ")
    assert_push "replay", {:binary, ""}
    assert_push "read", {:binary, "first "}
    push(socket, "write", %{"data" => "x"})
    assert {:ok, "x"} = :gen_tcp.recv(shell, 0, 2_000)

    leave_shell(socket)
    wait_until(fn -> match?([%{viewers: 0}], Terminals.list()) end)
    :gen_tcp.send(shell, "second")
    Process.sleep(50)

    assert {:ok, _, socket} = Task.await(join_shell(%{"resume" => true}))
    assert_push "replay", {:binary, "first second"}
    assert [%{id: "1", container_id: "gitea", viewers: 1}] = Terminals.list()

    # It is still the same shell
    push(socket, "write", %{"data" => "y"})
    assert {:ok, "y"} = :gen_tcp.recv(shell, 0, 2_000)
    refute_receive {:docker, _, _, _}, 50
  end

  test "has the size of the browser that was used last" do
    %{socket: first} = open_shell()
    assert {:ok, _, _second} = Task.await(join_shell(%{"cols" => 40, "rows" => 20}))
    assert_receive {:docker, "/exec/shell/resize?w=40&h=20", _, conn}, 2_000
    respond(conn, 200)

    push(first, "write", %{"data" => "x"})
    assert_receive {:docker, "/exec/shell/resize?w=100&h=30", _, conn}, 2_000
    respond(conn, 200)
  end

  test "lets a full screen program draw everything again" do
    %{shell: shell} = open_shell()
    :gen_tcp.send(shell, "\e[?1049h")
    assert_push "read", {:binary, "\e[?1049h"}
    assert {:ok, _, _} = Task.await(join_shell())

    for rows <- [29, 30] do
      path = "/exec/shell/resize?w=100&h=#{rows}"
      assert_receive {:docker, ^path, _, conn}, 2_000
      respond(conn, 200)
    end
  end

  test "ends a shell that nobody comes back to" do
    Application.put_env(:homeyard, Terminals, unused_after: 0, forgotten_after: 100)
    %{socket: socket, create: %{"Cmd" => create}} = open_shell()
    "homeyard-shell-" <> shell_id = List.last(create)
    leave_shell(socket)
    assert assert_ended() == shell_id
    wait_until(fn -> Terminals.list() == [] end)

    # One that was used is kept for longer, and not ended when someone came back
    %{socket: socket, shell: shell} = open_shell()
    push(socket, "write", %{"data" => "x"})
    assert {:ok, "x"} = :gen_tcp.recv(shell, 0, 2_000)
    leave_shell(socket)
    assert {:ok, _, socket} = Task.await(join_shell())
    refute_receive {:docker, "/containers/gitea/exec", _, _}, 200
    leave_shell(socket)
    assert_ended()
  end

  test "ends a shell when asked to, and doesn't start another one instead" do
    Terminals.subscribe()
    %{socket: socket} = open_shell()
    assert_receive :terminals_changed
    Process.unlink(socket.channel_pid)
    :ok = Terminals.stop("1")
    assert_push "closed", %{}
    assert_ended()
    assert Terminals.list() == []

    assert {:error, %{reason: "The shell has ended"}} =
             Task.await(join_shell(%{"resume" => true}))

    refute_receive {:docker, _, _, _}, 50
  end

  test "ends the shells when Homeyard is stopped" do
    %{socket: socket} = open_shell()
    Process.unlink(socket.channel_pid)
    [{_, pid, _, _}] = DynamicSupervisor.which_children(Terminals.Supervisor)

    task =
      Task.async(fn -> DynamicSupervisor.terminate_child(Terminals.Supervisor, pid) end)

    # It waits for that
    assert_receive {:docker, "/containers/gitea/exec", _, conn}, 2_000
    refute Task.yield(task, 50)
    respond(conn, 201, %{"Id" => "hangup"})
    assert_receive {:docker, "/exec/hangup/start", _, conn}, 2_000
    respond(conn, 200)
    assert :ok = Task.await(task)
  end

  test "only opens a shell for the container that it is in" do
    open_shell()

    assert {:error, %{reason: "This terminal is of another container"}} =
             Task.await(join_shell(%{"container_id" => "other"}))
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
    Application.put_env(:homeyard, :docker_socket, "/nonexistent/docker.sock")

    assert {:error, %{reason: "Could not connect to Docker"}} = Task.await(join_shell())
  end

  describe "connecting" do
    test "needs a token from a page" do
      {:ok, login} = Homeyard.Login.set_up("correct horse", "correct horse")
      id = Homeyard.Login.visit(login)
      token = Phoenix.Token.sign(HomeyardWeb.Endpoint, "user socket", id)

      assert {:ok, socket} = connect(UserSocket, %{"token" => token})

      HomeyardWeb.Endpoint.subscribe(UserSocket.id(socket))
      Homeyard.Login.log_out(id)
      assert_receive %{event: "disconnect"}
      assert :error = connect(UserSocket, %{"token" => token})

      # Pages from before there was a login
      old = Phoenix.Token.sign(HomeyardWeb.Endpoint, "user socket", nil)
      assert :error = connect(UserSocket, %{"token" => old})
      assert :error = connect(UserSocket, %{"token" => "made up"})
      assert :error = connect(UserSocket, %{})
    end
  end
end
