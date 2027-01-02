defmodule Homeyard.Alerts.Alert do
  @moduledoc """
  A problem of a container, from when it started until it ended.
  """

  alias Homeyard.Containers.Container

  @derive Jason.Encoder
  defstruct [
    :id,
    :key,
    :container_id,
    :name,
    :problem,
    :exit_code,
    :started_at,
    :ended_at,
    # Whether it works again, and wasn't stopped or removed
    works: false
  ]

  @type problem :: :crashing | :failed | :unhealthy

  @type t :: %__MODULE__{
          id: String.t(),
          key: String.t(),
          container_id: Container.id(),
          name: String.t(),
          problem: problem(),
          exit_code: integer() | nil,
          started_at: DateTime.t(),
          ended_at: DateTime.t() | nil,
          works: boolean()
        }

  @problems %{"crashing" => :crashing, "failed" => :failed, "unhealthy" => :unhealthy}

  @doc """
  Reads one that was saved as JSON.
  """
  @spec new(map()) :: t() | nil
  def new(%{"id" => id, "key" => key, "name" => name, "problem" => problem} = saved)
      when is_map_key(@problems, problem) do
    with {:ok, started_at, _} <- DateTime.from_iso8601(saved["started_at"] || "") do
      %__MODULE__{
        id: id,
        key: key,
        container_id: saved["container_id"],
        name: name,
        problem: @problems[problem],
        exit_code: saved["exit_code"],
        started_at: started_at,
        ended_at: ended_at(saved["ended_at"]),
        works: saved["works"] == true
      }
    else
      _ -> nil
    end
  end

  def new(_saved), do: nil

  defp ended_at(nil), do: nil

  defp ended_at(text) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _} -> time
      _ -> nil
    end
  end

  @spec title(t()) :: String.t()
  def title(%{problem: :crashing, name: name}), do: "#{name} keeps crashing"
  def title(%{problem: :failed, name: name}), do: "#{name} stopped with an error"
  def title(%{problem: :unhealthy, name: name}), do: "#{name} isn't healthy"

  @spec text(t()) :: String.t()
  def text(%{problem: :crashing, exit_code: code}) when code not in [nil, 0],
    do: "Docker keeps restarting it. Its last exit code was #{code}."

  def text(%{problem: :crashing}), do: "Docker keeps restarting it."
  def text(%{problem: :failed, exit_code: code}), do: "Its exit code was #{code}."
  def text(%{problem: :unhealthy}), do: "It is running, but its health check is failing."

  @doc """
  How long the problem lasted, such as `5 minutes`.
  """
  @spec duration(t()) :: String.t()
  def duration(%{started_at: started_at, ended_at: ended_at}) do
    case DateTime.diff(ended_at, started_at, :minute) do
      minutes when minutes < 1 -> "less than a minute"
      minutes when minutes < 120 -> count(minutes, "minute")
      minutes when minutes < 48 * 60 -> count(div(minutes, 60), "hour")
      minutes -> count(div(minutes, 24 * 60), "day")
    end
  end

  defp count(1, unit), do: "1 #{unit}"
  defp count(count, unit), do: "#{count} #{unit}s"
end
