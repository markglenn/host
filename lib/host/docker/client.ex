defmodule Host.Docker.Client do
  require Logger

  # Start the user's shell, or sh when the user has none. That is common, as a
  # container can run as any user id. The exit keeps this process around while the
  # shell runs, as end_shell/2 finds it by its arguments.
  @shell_script """
  shell=$(grep "^$(id -un 2>/dev/null):" /etc/passwd 2>/dev/null | cut -d : -f 7)
  [ -x "$shell" ] || shell=/bin/sh
  "$shell"
  exit $?
  """

  # Hang up like a terminal that is closed. The process above leads the session,
  # so the kernel passes this on to what runs in the foreground. The name is only
  # put together inside the script, to not find the script itself.
  @hangup_script """
  for dir in /proc/[0-9]*; do
    if grep -q "host-shell-$1" "$dir/cmdline" 2>/dev/null; then
      kill -HUP "${dir#/proc/}"
    fi
  done
  """

  alias Host.Containers.Container
  alias Host.Docker.LogStream

  # The terminal in the browser keeps 1000 lines of history
  @log_tail 1000

  @middleware [{Tesla.Middleware.BaseUrl, "http://localhost"}, Tesla.Middleware.JSON]

  @spec socket_path() :: String.t()
  def socket_path, do: Application.get_env(:host, :docker_socket, "/var/run/docker.sock")

  @spec get_version() :: {:error, any()} | {:ok, String.t()}
  def get_version do
    case Tesla.get(client(), "/version") do
      {:ok, %{status: 200, body: %{"Version" => version}}} -> {:ok, version}
      {:ok, response} -> {:error, response.body}
      {:error, reason} -> {:error, reason}
    end
  end

  @spec list_containers(keyword()) :: {:error, any()} | {:ok, list(map())}
  def list_containers(opts \\ []) do
    # Determine if we should get all containers or not
    all = Keyword.get(opts, :all, false)

    case Tesla.get(client(), "/containers/json", query: [all: all]) do
      {:ok, response} ->
        {:ok, response.body}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec get_container(Container.id()) :: {:error, any()} | {:ok, map()}
  def get_container(container_id) do
    case Tesla.get(client(), "/containers/#{container_id}/json") do
      {:ok, response} ->
        {:ok, response.body}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec get_stats(Container.id()) :: {:error, any()} | {:ok, map()}
  def get_stats(container_id) do
    case Tesla.get(client(), "/containers/#{container_id}/stats", query: [stream: false]) do
      # The body is empty when the container is removed while it is measured
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, response} ->
        {:error, response.body}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec restart_container(Container.id()) :: {:error, any()} | {:ok, any()}
  def restart_container(container_id) do
    case Tesla.post(client(), "/containers/#{container_id}/restart", %{}) do
      {:ok, response} ->
        {:ok, response.body}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def stop_container(container_id, opts \\ []) do
    wait = Keyword.get(opts, :wait, 10)

    url = Tesla.build_url("/containers/#{container_id}/stop", t: wait)

    case Tesla.post(client(), url, %{}) do
      {:ok, response} ->
        {:ok, response.body}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def start_container(container_id) do
    case Tesla.post(client(), "/containers/#{container_id}/start", %{}) do
      {:ok, response} ->
        {:ok, response.body}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec watch_logs(Container.id()) :: {:ok, pid()}
  def watch_logs(container_id) do
    current = self()

    pid =
      spawn_link(fn ->
        url =
          Tesla.build_url("/containers/#{container_id}/logs",
            stdout: "true",
            stderr: "true",
            follow: "true",
            tail: @log_tail
          )

        # A quiet container sends nothing, so the stream must not time out
        adapter_opts = [response: :stream, receive_timeout: :infinity]

        with {:ok, %{"Config" => %{"Tty" => tty}}} <- get_container(container_id),
             {:ok, %{status: 200, body: body}} <-
               Tesla.get(client(), url, opts: [adapter: adapter_opts]) do
          # Only containers without a TTY have their output wrapped in frames
          output = if tty, do: body, else: LogStream.demultiplex(body)

          Enum.each(output, &send(current, {:terminal_read, &1}))
        else
          _ -> Logger.error("Failed to get logs for container: #{container_id}")
        end
      end)

    {:ok, pid}
  end

  @doc """
  Prepares a shell in a container, which runs once its exec is started.

  The `shell_id` is what `end_shell/2` finds the shell by.
  """
  @spec create_shell(Container.id(), String.t(), {pos_integer(), pos_integer()} | nil) ::
          {:ok, String.t()} | {:error, String.t()}
  def create_shell(container_id, shell_id, size) do
    params = %{
      AttachStdin: true,
      AttachStdout: true,
      AttachStderr: true,
      Tty: true,
      Cmd: ["/bin/sh", "-c", @shell_script, "host-shell-#{shell_id}"]
    }

    params =
      case size do
        {cols, rows} -> Map.put(params, :ConsoleSize, [rows, cols])
        nil -> params
      end

    create_exec(container_id, params)
  end

  @spec resize_shell(String.t(), {pos_integer(), pos_integer()}) :: :ok | {:error, String.t()}
  def resize_shell(exec_id, {cols, rows}) do
    client()
    |> Tesla.post("/exec/#{exec_id}/resize", %{}, query: [w: cols, h: rows])
    |> result()
  end

  @doc """
  Ends a shell. Docker can't end an exec, so this is done from inside the container.
  """
  @spec end_shell(Container.id(), String.t()) :: :ok | {:error, String.t()}
  def end_shell(container_id, shell_id) do
    params = %{Cmd: ["/bin/sh", "-c", @hangup_script, "sh", shell_id]}

    with {:ok, exec_id} <- create_exec(container_id, params) do
      client() |> Tesla.post("/exec/#{exec_id}/start", %{Detach: true}) |> result()
    end
  end

  @doc """
  Describes an error for the user: the body of a response, or why there was none.
  """
  @spec error_message(any()) :: String.t()
  def error_message(%{"message" => message}), do: message
  def error_message(:unexpected_response), do: "Unexpected response from Docker"
  def error_message(_reason), do: "Could not connect to Docker"

  defp create_exec(container_id, params) do
    case Tesla.post(client(), "/containers/#{container_id}/exec", params) do
      {:ok, %{status: 201, body: %{"Id" => exec_id}}} -> {:ok, exec_id}
      response -> result(response)
    end
  end

  defp result({:ok, %{status: status}}) when status in 200..299, do: :ok
  defp result({:ok, %{body: %{"message" => _} = body}}), do: {:error, error_message(body)}
  defp result({:ok, _response}), do: {:error, error_message(:unexpected_response)}
  defp result({:error, reason}), do: {:error, error_message(reason)}

  defp client do
    Tesla.client(
      @middleware,
      {Host.Docker.FinchAdapter, name: Host.Finch, unix_socket: socket_path()}
    )
  end
end
