defmodule Mix.Tasks.Dev.Reset do
  @shortdoc "Starts over in development, such as for the first visit"

  @moduledoc """
  Starts over with an empty database and no apps, as on the first visit.

      mix dev.reset
      mix dev.reset --restore

  Nothing is deleted: the database, apps and backups go to `data/before-reset`, and
  `--restore` puts them back. That deletes those that were made in the meantime, so
  uninstall the apps of then first. Containers and volumes of Docker stay as they are.

  Stop Homeyard before running this.
  """
  use Mix.Task

  @type paths :: %{database: Path.t(), apps: Path.t(), backups: Path.t(), aside: Path.t()}

  @impl true
  def run(args) do
    if Mix.env() != :dev, do: Mix.raise("This is only for development")
    Mix.Task.run("app.config")
    check_stopped()

    case args do
      [] ->
        finish(set_aside(paths()))
        Mix.Task.run("ecto.setup")
        Mix.shell().info("Homeyard is empty. To go back, run: mix dev.reset --restore")

      ["--restore"] ->
        finish(restore(paths()))
        Mix.shell().info("Everything is back as it was")

      _ ->
        Mix.raise("Use mix dev.reset, or mix dev.reset --restore")
    end
  end

  defp finish(:ok), do: :ok
  defp finish({:error, message}), do: Mix.raise(message)

  defp paths do
    database = Homeyard.Repo.config()[:database]
    apps = Application.fetch_env!(:homeyard, Homeyard.Apps)

    %{
      database: database,
      apps: apps[:data_dir],
      backups: apps[:backups_dir],
      aside: database |> Path.dirname() |> Path.join("before-reset")
    }
  end

  # It would go on with files that were moved
  defp check_stopped do
    http = Application.fetch_env!(:homeyard, HomeyardWeb.Endpoint)[:http]

    with {:ok, socket} <- :gen_tcp.connect({127, 0, 0, 1}, http[:port], [], 1_000) do
      :gen_tcp.close(socket)
      Mix.raise("Something runs on port #{http[:port]}. Stop Homeyard first")
    end
  end

  @doc false
  @spec set_aside(paths()) :: :ok | {:error, String.t()}
  def set_aside(paths) do
    if File.exists?(paths.aside) do
      {:error, "#{paths.aside} is still there from before. Run mix dev.reset --restore first"}
    else
      File.mkdir_p!(paths.aside)
      for {path, kept} <- moves(paths), File.exists?(path), do: File.rename!(path, kept)
      :ok
    end
  end

  @doc false
  @spec restore(paths()) :: :ok | {:error, String.t()}
  def restore(paths) do
    installed = [paths.apps, "*", "app.yml"] |> Path.join() |> Path.wildcard()

    cond do
      not File.dir?(paths.aside) ->
        {:error, "There is nothing to restore in #{paths.aside}"}

      # Their containers would be left without Homeyard knowing them
      installed != [] ->
        names = Enum.map_join(installed, ", ", &(&1 |> Path.dirname() |> Path.basename()))
        {:error, "Uninstall these apps first, or stop managing them: #{names}"}

      true ->
        for {path, kept} <- moves(paths) do
          File.rm_rf!(path)
          if File.exists?(kept), do: File.rename!(kept, path)
        end

        File.rmdir!(paths.aside)
        :ok
    end
  end

  # SQLite has the newest changes in files next to the database
  defp moves(paths) do
    database = for suffix <- ["", "-wal", "-shm"], do: paths.database <> suffix

    for path <- database ++ [paths.apps, paths.backups],
        do: {path, Path.join(paths.aside, Path.basename(path))}
  end
end
