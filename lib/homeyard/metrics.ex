defmodule Homeyard.Metrics do
  @moduledoc """
  Reads CPU, memory and storage usage of the machine Homeyard runs on.

  CPU and memory come from `/proc`, or from `Homeyard.Metrics.Mac` on macOS. They are
  `nil` on other systems.
  """

  alias Homeyard.Metrics.Mac

  @type cpu_times :: {busy :: number(), total :: number()}
  @type usage :: %{used: non_neg_integer(), total: pos_integer(), free: non_neg_integer()}
  @type t :: %{cpu_times: cpu_times() | nil, memory: usage() | nil, storage: usage() | nil}

  @spec sample() :: t()
  def sample do
    proc = Application.get_env(:homeyard, :proc)

    if proc == nil and Mac.mac?() do
      %{cpu_times: Mac.cpu_times(), memory: Mac.memory(), storage: storage()}
    else
      proc = proc || "/proc"

      %{
        cpu_times: read(Path.join(proc, "stat"), &parse_cpu_times/1),
        memory: read(Path.join(proc, "meminfo"), &parse_memory/1),
        storage: storage()
      }
    end
  end

  @doc """
  The percentage of time the CPU was busy between two samples.
  """
  @spec cpu_percent(cpu_times() | nil, cpu_times() | nil) :: float() | nil
  def cpu_percent({busy, total}, {new_busy, new_total}) when new_total > total do
    (100 * (new_busy - busy) / (new_total - total)) |> max(0.0) |> min(100.0)
  end

  def cpu_percent(_previous, _current), do: nil

  @spec parse_cpu_times(String.t()) :: cpu_times() | nil
  def parse_cpu_times("cpu " <> rest) do
    # Guest time is already part of user time, so only the first 8 are counted
    [user, nice, system, idle, iowait | other] =
      rest
      |> String.split("\n", parts: 2)
      |> hd()
      |> String.split()
      |> Enum.take(8)
      |> Enum.map(&String.to_integer/1)

    busy = user + nice + system + Enum.sum(other)
    {busy, busy + idle + iowait}
  end

  def parse_cpu_times(_), do: nil

  @spec parse_memory(String.t()) :: usage() | nil
  def parse_memory(meminfo) do
    with [_, total] <- Regex.run(~r/^MemTotal:\s+(\d+) kB/m, meminfo),
         [_, free] <- Regex.run(~r/^MemAvailable:\s+(\d+) kB/m, meminfo) do
      total = String.to_integer(total) * 1024
      free = String.to_integer(free) * 1024

      %{used: total - free, total: total, free: free}
    else
      _ -> nil
    end
  end

  @spec parse_storage(String.t()) :: usage() | nil
  def parse_storage(df) do
    with [_header, line | _] <- String.split(df, "\n"),
         [_, used, free] <- Regex.run(~r/\s\d+\s+(\d+)\s+(\d+)\s+\d+%/, line) do
      used = String.to_integer(used) * 1024
      free = String.to_integer(free) * 1024

      # Reserved blocks are left out, so this can be less than the disk's size
      %{used: used, total: max(used + free, 1), free: free}
    else
      _ -> nil
    end
  end

  @doc """
  The usage of the disk that a path is on.
  """
  @spec disk(Path.t()) :: usage() | nil
  def disk(path) do
    case System.cmd("df", ["-Pk", path], stderr_to_stdout: true) do
      {output, 0} -> parse_storage(output)
      _ -> nil
    end
  end

  defp storage do
    root =
      case Homeyard.Machine.local("/") do
        {:ok, local} -> local
        # Has the size of the disk that Docker uses
        :error -> "/"
      end

    disk(root)
  end

  defp read(path, parser) do
    case File.read(path) do
      {:ok, content} -> parser.(content)
      {:error, _} -> nil
    end
  end
end
