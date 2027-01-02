defmodule Homeyard.Containers.Stats do
  @moduledoc """
  CPU and memory usage of a container, calculated the same as `docker stats`.
  """
  defstruct [:cpu_percent, :memory]

  @type t :: %__MODULE__{cpu_percent: float() | nil, memory: non_neg_integer() | nil}

  @spec new(map()) :: t()
  def new(stats) do
    %__MODULE__{
      cpu_percent: cpu_percent(stats["cpu_stats"], stats["precpu_stats"]),
      memory: memory(stats["memory_stats"])
    }
  end

  # A container that just started has no previous measurement
  defp cpu_percent(
         %{"cpu_usage" => %{"total_usage" => cpu}, "system_cpu_usage" => system} = current,
         %{"cpu_usage" => %{"total_usage" => previous_cpu}, "system_cpu_usage" => previous_system}
       )
       when system > previous_system do
    max(
      100 * (current["online_cpus"] || 1) * (cpu - previous_cpu) / (system - previous_system),
      0.0
    )
  end

  defp cpu_percent(_current, _previous), do: nil

  # The file cache is given back when needed, so it doesn't count as used.
  # Its name depends on the cgroup version.
  defp memory(%{"usage" => usage} = memory) do
    details = memory["stats"] || %{}
    max(usage - (details["total_inactive_file"] || details["inactive_file"] || 0), 0)
  end

  defp memory(_), do: nil
end
