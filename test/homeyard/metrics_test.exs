defmodule Homeyard.MetricsTest do
  use ExUnit.Case, async: true

  alias Homeyard.Metrics

  test "parse_cpu_times/1 counts idle and iowait as not busy, and guest time once" do
    stat = "cpu  10 1 5 100 20 2 3 4 9 9\ncpu0 1 1 1 1 1 1 1 1 1 1\n"
    assert Metrics.parse_cpu_times(stat) == {25, 145}
  end

  test "cpu_percent/2 is the busy share between samples" do
    assert Metrics.cpu_percent({10, 100}, {35, 200}) == 25.0
    assert Metrics.cpu_percent({10, 100}, {10, 100}) == nil
    assert Metrics.cpu_percent(nil, {10, 100}) == nil
  end

  test "parse_memory/1 uses the available memory" do
    meminfo = "MemTotal:       1000 kB\nMemFree:         100 kB\nMemAvailable:    400 kB\n"

    assert Metrics.parse_memory(meminfo) ==
             %{used: 600 * 1024, total: 1000 * 1024, free: 400 * 1024}
  end

  test "parse_storage/1 reads the output of df" do
    df = """
    Filesystem       1024-blocks     Used  Available Capacity Mounted on
    /dev/mapper/root  1000 200 700       23% /
    """

    assert Metrics.parse_storage(df) == %{used: 200 * 1024, total: 900 * 1024, free: 700 * 1024}
    assert Metrics.parse_storage("df: failed") == nil
  end
end
