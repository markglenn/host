defmodule Host.Apps.Compose do
  @moduledoc """
  Runs `docker compose` for an installed app.
  """

  @max_line 65_536

  # What Docker itself needs. Others that Host was started with, such as its
  # secret key, mustn't end up in an app that uses the same name.
  @kept ~w(PATH HOME USER LANG TMPDIR XDG_RUNTIME_DIR XDG_CONFIG_HOME SSL_CERT_FILE SSL_CERT_DIR
           HTTP_PROXY HTTPS_PROXY NO_PROXY http_proxy https_proxy no_proxy)

  @doc """
  Runs a Compose command, calling `fun` with every progress event.

  The variables are passed in the environment as well as in the app's `.env`,
  as Compose would otherwise prefer variables that Host itself was started with.
  """
  @spec run(Path.t(), String.t(), map(), [String.t()], (map() -> any())) ::
          :ok | {:error, String.t()}
  def run(path, project, variables, args, fun \\ fn _event -> :ok end) do
    [command | command_args] = Application.fetch_env!(:host, Host.Apps)[:compose]

    case System.find_executable(command) do
      nil ->
        {:error, "#{command} is not installed"}

      executable ->
        options =
          ["--progress", "json", "--project-name", project] ++
            project_directory(path) ++ ["--file"]

        port =
          Port.open({:spawn_executable, executable}, [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            {:line, @max_line},
            args: command_args ++ options ++ [Path.join(path, "docker-compose.yml") | args],
            cd: path,
            env:
              for {name, value} <- environment(variables) do
                {to_charlist(name), if(value, do: to_charlist(value), else: false)}
              end
          ])

        receive_output(port, fun, "")
    end
  end

  @doc """
  Runs a Compose command that has an answer, for a file that isn't installed.
  """
  @spec output(Path.t(), String.t(), map(), [String.t()]) ::
          {:ok, String.t()} | {:error, String.t()}
  def output(path, project, variables, args) do
    [command | command_args] = Application.fetch_env!(:host, Host.Apps)[:compose]
    options = ["--project-name", project, "--file", "docker-compose.yml"]

    # Warnings would otherwise be in the middle of the answer
    script = ~s(exec "$@" 2> .errors)

    if System.find_executable(command) do
      case System.cmd("sh", ["-c", script, "sh", command | command_args ++ options ++ args],
             cd: path,
             env: environment(variables) |> Enum.to_list()
           ) do
        {output, 0} -> {:ok, output}
        {_output, status} -> {:error, error(path, status)}
      end
    else
      {:error, "#{command} is not installed"}
    end
  end

  @doc """
  The last lines that a service logged.
  """
  @spec last_logs(Path.t(), String.t(), map(), String.t()) :: String.t()
  def last_logs(path, project, variables, service) do
    [command | command_args] = Application.fetch_env!(:host, Host.Apps)[:compose]

    args =
      ["--project-name", project, "--file", "docker-compose.yml", "logs"] ++
        ["--no-color", "--no-log-prefix", "--tail", "5", service]

    {output, _status} =
      System.cmd(command, command_args ++ args,
        cd: path,
        env: environment(variables) |> Enum.to_list(),
        stderr_to_stdout: true
      )

    output |> String.replace_invalid() |> String.trim() |> String.slice(0, 2_000)
  end

  defp error(path, status) do
    path
    |> Path.join(".errors")
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.reject(&(&1 =~ "level=warning"))
    |> case do
      [] ->
        "Exited with code #{status}"

      lines ->
        lines |> Enum.join("\n") |> String.replace("#{path}/docker-compose.yml", "the file")
    end
  end

  @doc """
  Whether a variable is for Docker, and so can't be chosen for an app.
  """
  @spec own_variable?(String.t()) :: boolean()
  def own_variable?(name),
    do: name in @kept or String.starts_with?(name, ["DOCKER_", "COMPOSE_", "BUILDKIT_"])

  defp environment(variables) do
    unset = for {name, _value} <- System.get_env(), not own_variable?(name), do: {name, nil}
    variables = for {name, value} <- variables, not own_variable?(name), do: {name, value}
    Map.merge(Map.new(unset), Map.new(variables))
  end

  # Docker needs the path on the machine for folders such as ./data
  defp project_directory(path) do
    case Host.Machine.real(path) do
      {:ok, real} when real != path -> ["--project-directory", real]
      _ -> []
    end
  end

  @doc """
  Removes an image, unless a container still uses it.
  """
  @spec remove_image(Path.t(), String.t()) :: :ok
  def remove_image(path, image) do
    docker = Application.fetch_env!(:host, Host.Apps)[:docker]
    System.cmd(docker, ["image", "rm", image], cd: path, stderr_to_stdout: true)
    :ok
  end

  defp receive_output(port, fun, last_message) do
    receive do
      {^port, {:data, {_eol, line}}} ->
        receive_output(port, fun, handle_line(line, fun) || last_message)

      {^port, {:exit_status, 0}} ->
        :ok

      {^port, {:exit_status, status}} ->
        {:error, if(last_message == "", do: "Exited with code #{status}", else: last_message)}
    end
  end

  # Returns text that may explain a failure
  defp handle_line(line, fun) do
    case Jason.decode(line) do
      {:ok, %{"message" => message}} when is_binary(message) ->
        message

      {:ok, %{"id" => _} = event} ->
        fun.(event)
        nil

      {:ok, _other} ->
        nil

      {:error, _reason} ->
        if String.trim(line) != "", do: String.trim(line)
    end
  end
end
