defmodule Homeyard.Apps.Folder do
  @moduledoc """
  The folder that an app is installed in.

  It has a few files of Homeyard. An app can also have its own data there, when its
  Compose file connects a folder such as `./data`. Everything that isn't a file
  of Homeyard counts as that, and is treated as carefully as a volume.

  An app often runs as another user, so Homeyard may not be able to read or delete
  its files.
  """

  alias Homeyard.Apps.App

  @files ["docker-compose.yml", ".env", App.manifest()]

  # As the user pasted it, for an app that isn't from the store
  @original "compose.original.yml"
  @all_files [@original | @files]

  # Only used to delete files that Homeyard may not delete itself
  @image "busybox:1.37"

  @doc """
  The files of Homeyard that every app has.
  """
  @spec files() :: [String.t()]
  def files, do: @files

  def original, do: @original

  @spec data?(Path.t()) :: boolean()
  def data?(path) do
    case File.ls(path) do
      {:ok, names} -> names -- @all_files != []
      {:error, _reason} -> false
    end
  end

  @doc """
  Deletes the files of Homeyard, but not the app's data.
  """
  @spec delete_files(Path.t()) :: :ok
  def delete_files(path) do
    for file <- @all_files, do: File.rm(Path.join(path, file))
    # Only works when it is empty
    File.rmdir(path)
    :ok
  end

  @doc """
  Deletes the folder with the app's data.
  """
  @spec delete(Path.t()) :: :ok | {:error, String.t()}
  def delete(path) do
    with {:error, _reason, _file} <- File.rm_rf(path),
         :ok <- delete_as_root(path),
         {:error, reason, _file} <- File.rm_rf(path) do
      {:error, "Can't delete #{path}: #{:file.format_error(reason)}"}
    else
      {:ok, _files} -> :ok
      {:error, message} -> {:error, message}
    end
  end

  # Only gets this folder, and leaves other disks alone
  defp delete_as_root(path) do
    docker = Application.fetch_env!(:homeyard, Homeyard.Apps)[:docker]

    with {:ok, real} <- Homeyard.Machine.real(path),
         {_output, 0} <-
           System.cmd(
             docker,
             ~w(run --rm --network none --user 0:0 --label homeyard.helper=true --mount) ++
               ["type=bind,source=#{real},target=/folder", @image] ++
               ~w(find /folder -xdev -mindepth 1 -delete),
             cd: path,
             stderr_to_stdout: true
           ) do
      :ok
    else
      :error ->
        {:error, "Can't delete #{path}, as Homeyard doesn't know where it is on this machine"}

      {output, _status} ->
        {:error, "Can't delete #{path}: #{String.trim(output)}"}
    end
  end

  @doc """
  Moves the folder out of the way, to be deleted later. Its data can't be
  replaced where it is, as Homeyard may not be allowed to.
  """
  @spec set_aside(Path.t()) :: {:ok, Path.t()} | {:error, String.t()}
  def set_aside(path) do
    # The dot keeps it from being seen as an app
    aside = Path.join(Path.dirname(path), ".old-" <> Path.basename(path))

    with :ok <- delete(aside),
         :ok <- rename(path, aside) do
      for file <- @all_files, do: File.rm(Path.join(aside, file))
      {:ok, aside}
    end
  end

  defp rename(path, aside) do
    case File.rename(path, aside) do
      {:error, reason} when reason != :enoent ->
        {:error, "Can't move #{path}: #{:file.format_error(reason)}"}

      _ ->
        :ok
    end
  end
end
