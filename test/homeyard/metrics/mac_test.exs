defmodule Homeyard.Metrics.MacTest do
  use ExUnit.Case, async: true

  alias Homeyard.Metrics
  alias Homeyard.Metrics.Mac

  test "add/3 makes times that give the percentage between two samples" do
    first = Mac.add({0, 0}, 1_000, 80)
    second = first |> Mac.add(3_000, 10) |> Mac.add(1_000, 50)
    assert Metrics.cpu_percent(first, second) == 20.0
  end

  test "parse_memory/1 uses the available memory" do
    data = [system_total_memory: 1000, free_memory: 100, available_memory: 400]
    assert Mac.parse_memory(data) == %{used: 600, total: 1000, free: 400}
    assert Mac.parse_memory([]) == nil
  end

  @tag :mac
  test "measures this Mac" do
    previous = Mac.cpu_times()
    Process.sleep(100)
    percent = Metrics.cpu_percent(previous, Mac.cpu_times())
    assert percent >= 0 and percent <= 100

    assert %{used: used, total: total, free: free} = Mac.memory()
    assert used > 0 and free > 0 and used + free == total
  end
end
