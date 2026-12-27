defmodule Host.Apps.Compose do
  @moduledoc """
  Runs `docker compose` for an installed app.
  """

  @max_line 65_536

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
        options = ["--progress", "json", "--project-name", project, "--file"]

        port =
          Port.open({:spawn_executable, executable}, [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            {:line, @max_line},
            args: command_args ++ options ++ [Path.join(path, "docker-compose.yml") | args],
            cd: path,
            env: Enum.map(variables, fn {k, v} -> {to_charlist(k), to_charlist(v)} end)
          ])

        receive_output(port, fun, "")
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
