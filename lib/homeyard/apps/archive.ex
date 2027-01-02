defmodule Homeyard.Apps.Archive do
  @moduledoc """
  Reads and writes the files of apps, as tar archives.

  Homeyard may not have access to them, so Docker does this. It can only do so in a
  container. A helper is created for that from the app's own image, as that is
  always there. It is never started.
  """

  alias Homeyard.Docker.Client
  alias Homeyard.Machine
  alias Homeyard.Metrics

  # A volume or folder is mounted here in the helper
  @parent "/homeyard-backup"
  @mount "/homeyard-backup/data"

  @report_every 25_000_000

  # A full disk would also break the apps that use it
  @keep_free 1_000_000_000

  @doc """
  Where the files are in a helper.
  """
  def mount, do: @mount

  @doc """
  Where an archive of `mount/0` is extracted.
  """
  def parent, do: @parent

  @doc """
  An image to make a helper with, from the Compose file in a folder. Any will do,
  but this one is there already or needed anyway.
  """
  @spec image(Path.t()) :: {:ok, String.t()} | {:error, String.t()}
  def image(path) do
    path = Path.join(path, "docker-compose.yml")

    with {:ok, %{"services" => services}} when is_map(services) <- YamlElixir.read_from_file(path),
         image when is_binary(image) <- Enum.find_value(services, fn {_, s} -> s["image"] end) do
      {:ok, image}
    else
      _ -> {:error, "The app has no image"}
    end
  end

  # Docker would add the files that the image has there without the option
  @spec volume(String.t()) :: map()
  def volume(name),
    do: %{Type: "volume", Source: name, Target: @mount, VolumeOptions: %{NoCopy: true}}

  @doc """
  A folder, by its path on the machine.
  """
  @spec folder(Path.t()) :: map()
  def folder(path), do: %{Type: "bind", Source: path, Target: @mount}

  @doc """
  Calls `fun` with the ID of a helper that has `mount`.
  """
  @spec with_helper(String.t(), String.t(), String.t(), map(), (String.t() -> result)) ::
          result | {:error, String.t()}
        when result: any()
  def with_helper(name, title, image, mount, fun) do
    params = %{
      Image: image,
      # Never runs, but Docker wants one for images that have none
      Cmd: ["true"],
      Labels: %{"homeyard.helper" => "true", "homeyard.name" => title},
      HostConfig: %{NetworkMode: "none", Mounts: [mount]}
    }

    # One can be left from when Homeyard was stopped
    with :ok <- Client.delete_container(name),
         {:ok, helper} <- Client.create_container(name, params) do
      try do
        fun.(helper)
      after
        Client.delete_container(name)
      end
    end
  end

  @doc """
  The last part of an archive, for `validate_end/2`.
  """
  @spec tail(binary(), binary()) :: binary()
  def tail(_tail, data) when byte_size(data) >= 1024,
    do: :binary.copy(binary_part(data, byte_size(data), -1024))

  def tail(tail, data) do
    all = tail <> data
    binary_part(all, byte_size(all), -min(byte_size(all), 1024))
  end

  @doc """
  Checks that an archive is complete. When Docker can't read something halfway, its
  response just ends. A complete one always ends with two empty blocks.
  """
  @spec validate_end(non_neg_integer(), binary()) :: :ok | {:error, String.t()}
  def validate_end(read, tail) do
    if rem(read, 512) == 0 and tail == <<0::size(1024)-unit(8)>>,
      do: :ok,
      else: {:error, "Docker couldn't read all data of the app"}
  end

  @doc """
  Copies the files of a volume or folder to an empty folder of the machine, with
  their owners. Calls `report` with the number of bytes that were read.
  """
  @spec copy(String.t(), String.t(), map(), Path.t(), (non_neg_integer() -> any())) ::
          :ok | {:error, String.t()}
  def copy(app_id, image, from, to, report) do
    name = "homeyard-move-#{app_id}"
    title = "Moving the files of #{app_id}"

    with_helper(name <> "-from", title, image, Map.put(from, :ReadOnly, true), fn source ->
      with_helper(name <> "-to", title, image, folder(to), fn target ->
        pipe(source, target, to, report)
      end)
    end)
  end

  # Docker is read in another process, which waits until each part was written
  defp pipe(source, target, to, report) do
    writer = self()
    ref = make_ref()

    reader =
      Task.async(fn ->
        result = read(source, to, writer, ref)
        send(writer, {ref, :end})
        result
      end)

    body = fn -> receive_data(reader.pid, ref, report) end |> Stream.repeatedly()
    body = Stream.take_while(body, & &1)

    try do
      case Client.write_archive(target, @parent, body) do
        :ok ->
          Task.await(reader, :infinity)

        error ->
          # What went wrong with reading says more
          case Task.yield(reader, 0) do
            {:ok, {:error, message}} -> {:error, message}
            _ -> error
          end
      end
    after
      Task.shutdown(reader, :brutal_kill)
    end
  end

  # Progress can only be reported by the process that was started for it
  defp receive_data(reader, ref, report) do
    receive do
      {^ref, :end} ->
        nil

      {^ref, {:read, bytes}} ->
        report.(bytes)
        receive_data(reader, ref, report)

      {^ref, data} ->
        send(reader, {ref, :next})
        data
    end
  end

  defp read(source, to, writer, ref) do
    {:ok, local} = Machine.local(to)
    report = &send(writer, {ref, {:read, &1}})
    state = %{read: 0, tail: "", reported: nil, error: nil}

    result =
      Client.read_archive(source, @mount, state, fn data, state ->
        case check_space(state, local, report) do
          %{error: nil} = state ->
            send(writer, {ref, data})
            receive do: ({^ref, :next} -> :ok)
            {:cont, %{state | read: state.read + byte_size(data), tail: tail(state.tail, data)}}

          state ->
            {:halt, state}
        end
      end)

    case result do
      {:ok, %{error: nil} = state} -> validate_end(state.read, state.tail)
      {:ok, %{error: message}} -> {:error, message}
      {:error, message} -> {:error, message}
    end
  rescue
    error -> {:error, Exception.message(error)}
  end

  @doc """
  Calls `report` once in a while with the number of bytes in `read`, and sets the
  `error` when the disk with `path` gets full.
  """
  def check_space(state, path, report, message \\ "There isn't enough space on the disk") do
    step = div(state.read, @report_every)

    if step == state.reported do
      state
    else
      report.(state.read)

      case Metrics.disk(path) do
        %{free: free} when free < @keep_free -> %{state | error: message}
        _ -> %{state | reported: step}
      end
    end
  end
end
