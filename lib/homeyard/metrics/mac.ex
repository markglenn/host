defmodule Homeyard.Metrics.Mac do
  @moduledoc """
  Measures the CPU and memory of a Mac, which has no `/proc`.

  This uses `os_mon`, a part of Erlang that is only started on macOS. It tells how
  busy the CPU was since the same process asked before. So one process asks, and
  adds it up to a time like the one in `/proc/stat`, for any number of pages.
  """
  use GenServer

  alias Homeyard.Metrics

  # Other systems don't have os_mon among their applications
  @compile {:no_warn_undefined, [:cpu_sup, :memsup]}

  @spec mac?() :: boolean()
  def mac?, do: :os.type() == {:unix, :darwin}

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @spec cpu_times() :: Metrics.cpu_times()
  def cpu_times, do: GenServer.call(__MODULE__, :cpu_times)

  @spec memory() :: Metrics.usage() | nil
  def memory, do: parse_memory(:memsup.get_system_memory_data())

  @doc """
  Reads what `os_mon` knows about the memory, where memory that can be freed
  counts as available, like on Linux.
  """
  @spec parse_memory(keyword()) :: Metrics.usage() | nil
  def parse_memory(data) do
    with total when is_integer(total) and total > 0 <- data[:system_total_memory],
         free when is_integer(free) <- data[:available_memory] do
      %{used: total - free, total: total, free: free}
    else
      _ -> nil
    end
  end

  @doc """
  Adds a time in which the CPU was busy for a percentage of it.
  """
  @spec add(Metrics.cpu_times(), number(), number()) :: Metrics.cpu_times()
  def add({busy, total}, elapsed, percent), do: {busy + elapsed * percent / 100, total + elapsed}

  @impl true
  def init(nil) do
    # The first answer is about the time since the Mac was started
    :cpu_sup.util()
    {:ok, %{times: {0, 0}, at: now()}}
  end

  @impl true
  def handle_call(:cpu_times, _from, state) do
    state =
      case :cpu_sup.util() do
        percent when is_number(percent) ->
          at = now()
          %{times: add(state.times, at - state.at, percent), at: at}

        {:error, _reason} ->
          state
      end

    {:reply, state.times, state}
  end

  defp now, do: System.monotonic_time(:microsecond)
end
