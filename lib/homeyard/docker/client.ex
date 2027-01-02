defmodule Homeyard.Docker.Client do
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
    if grep -q "homeyard-shell-$1" "$dir/cmdline" 2>/dev/null; then
      kill -HUP "${dir#/proc/}"
    fi
  done
  """

  alias Homeyard.Containers.Container
  alias Homeyard.Docker.LogStream

  # The terminal in the browser keeps 1000 lines of history
  @log_tail 1000

  # Docker can be busy for a while with a large file
  @archive_options [receive_timeout: :timer.minutes(10)]

  @middleware [{Tesla.Middleware.BaseUrl, "http://localhost"}, Tesla.Middleware.JSON]

  @spec socket_path() :: String.t()
  def socket_path, do: Application.get_env(:homeyard, :docker_socket, "/var/run/docker.sock")

  @spec get_version() :: {:error, any()} | {:ok, String.t()}
  def get_version do
    case Tesla.get(client(), "/version") do
      {:ok, %{status: 200, body: %{"Version" => version}}} -> {:ok, version}
      {:ok, response} -> {:error, response.body}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  What Docker can run containers with, by name.
  """
  @spec list_runtimes() :: {:error, any()} | {:ok, map()}
  def list_runtimes do
    case Tesla.get(client(), "/info") do
      {:ok, %{status: 200, body: %{"Runtimes" => %{} = runtimes}}} -> {:ok, runtimes}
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
      Cmd: ["/bin/sh", "-c", @shell_script, "homeyard-shell-#{shell_id}"]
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
  The volumes that Compose made for a project.
  """
  @spec list_volumes(String.t()) :: {:ok, [map()]} | {:error, String.t()}
  def list_volumes(project),
    do: list_volumes_by(%{label: ["com.docker.compose.project=#{project}"]})

  @spec list_volumes() :: {:ok, [map()]} | {:error, String.t()}
  def list_volumes, do: list_volumes_by(%{})

  defp list_volumes_by(filters) do
    case Tesla.get(client(), "/volumes", query: [filters: Jason.encode!(filters)]) do
      {:ok, %{status: 200, body: %{"Volumes" => volumes}}} -> {:ok, volumes || []}
      response -> failure(response)
    end
  end

  @spec create_volume(map()) :: :ok | {:error, String.t()}
  def create_volume(params), do: client() |> Tesla.post("/volumes/create", params) |> result()

  @spec delete_volume(String.t()) :: :ok | {:error, String.t()}
  def delete_volume(name), do: client() |> Tesla.delete("/volumes/#{name}") |> result()

  @spec create_container(String.t(), map()) :: {:ok, Container.id()} | {:error, String.t()}
  def create_container(name, params) do
    case Tesla.post(client(), "/containers/create", params, query: [name: name]) do
      {:ok, %{status: 201, body: %{"Id" => id}}} -> {:ok, id}
      response -> failure(response)
    end
  end

  @doc """
  An image that is on this machine.
  """
  @spec get_image(String.t()) :: {:ok, map()} | {:error, String.t()}
  def get_image(id) do
    case Tesla.get(client(), "/images/#{id}/json") do
      {:ok, %{status: 200, body: %{} = image}} -> {:ok, image}
      response -> failure(response)
    end
  end

  @doc """
  Gives an image a name, which another image may have now.
  """
  @spec tag_image(String.t(), String.t()) :: :ok | {:error, String.t()}
  def tag_image(id, name) do
    # A colon before the last slash is of a port
    [_, repo, tag] =
      Regex.run(
        ~r{\A(.+?)(?::([^:/]+))?\z},
        name <> if(name =~ ~r{:[^:/]+\z}, do: "", else: ":latest")
      )

    client() |> Tesla.post("/images/#{id}/tag", nil, query: [repo: repo, tag: tag]) |> result()
  end

  @doc """
  Deletes a container with its unnamed volumes, if it is there.
  """
  @spec delete_container(String.t()) :: :ok | {:error, String.t()}
  def delete_container(name) do
    case Tesla.delete(client(), "/containers/#{name}", query: [force: true, v: true]) do
      {:ok, %{status: 404}} -> :ok
      response -> result(response)
    end
  end

  @doc """
  Reads a folder of a container as a tar archive, which can be a large one.

  Calls `fun` with each part and `acc`. It returns `{:cont, acc}`, or
  `{:halt, acc}` to stop. Docker waits for it, so only a part is in memory.
  """
  @spec read_archive(Container.id(), Path.t(), acc, (binary(), acc ->
                                                       {:cont, acc} | {:halt, acc})) ::
          {:ok, acc} | {:error, String.t()}
        when acc: any()
  def read_archive(container_id, path, acc, fun) do
    request = archive_request(:get, container_id, [path: path], nil)

    handle = fn
      {:status, status}, {_status, body, acc} ->
        {:cont, {status, body, acc}}

      {:data, data}, {200, body, acc} ->
        with({next, acc} <- fun.(data, acc), do: {next, {200, body, acc}})

      {:data, data}, {status, body, acc} ->
        {:cont, {status, body <> data, acc}}

      _other, state ->
        {:cont, state}
    end

    case Finch.stream_while(request, Homeyard.Finch, {nil, "", acc}, handle, @archive_options) do
      {:ok, {200, _body, acc}} -> {:ok, acc}
      {:ok, {_status, body, _acc}} -> archive_error(body)
      {:error, reason, _acc} -> {:error, error_message(reason)}
    end
  end

  @doc """
  Extracts a tar archive in a folder of a container, keeping the owners of files.
  """
  @spec write_archive(Container.id(), Path.t(), Enumerable.t()) :: :ok | {:error, String.t()}
  def write_archive(container_id, path, body) do
    query = [path: path, copyUIDGID: true]
    request = archive_request(:put, container_id, query, {:stream, body})

    case Finch.request(request, Homeyard.Finch, @archive_options) do
      {:ok, %{status: 200}} -> :ok
      {:ok, %{body: body}} -> archive_error(body)
      {:error, reason} -> {:error, error_message(reason)}
    end
  end

  defp archive_request(method, container_id, query, body) do
    url = "http://localhost/containers/#{container_id}/archive?#{URI.encode_query(query)}"
    headers = [{"content-type", "application/x-tar"}]
    Finch.build(method, url, headers, body, unix_socket: socket_path())
  end

  defp archive_error(body) do
    case Jason.decode(body) do
      {:ok, error} -> {:error, error_message(error)}
      {:error, _reason} -> {:error, error_message(:unexpected_response)}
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

  # For when something else than `:ok` was expected
  defp failure(response) do
    with :ok <- result(response), do: {:error, error_message(:unexpected_response)}
  end

  defp client do
    Tesla.client(
      @middleware,
      {Homeyard.Docker.FinchAdapter, name: Homeyard.Finch, unix_socket: socket_path()}
    )
  end
end
