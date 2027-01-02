defmodule Homeyard.Containers.ContainerTest do
  use ExUnit.Case, async: true

  alias Homeyard.Containers.Container
  alias Homeyard.Containers.Stats

  defp container(state, status \\ "", ports \\ []) do
    Container.new(%{
      "Id" => "abc",
      "Names" => ["/web"],
      "State" => state,
      "Status" => status,
      "Ports" => ports,
      "Image" => "web",
      "Labels" => %{}
    })
  end

  defp port(private, public),
    do: %{"IP" => "0.0.0.0", "PrivatePort" => private, "PublicPort" => public, "Type" => "tcp"}

  test "state/1 tells a crash from a restart by the user" do
    assert Container.state(container("restarting")) == :crashing
    assert Container.state(%{container("running") | status: "restarting"}) == :busy
    assert Container.state(container("exited")) == :stopped
    assert Container.state(container("running")) == :running
  end

  test "problem/1 ignores containers that were stopped" do
    assert Container.problem(container("exited", "Exited (0) 2 hours ago")) == nil
    assert Container.problem(container("exited", "Exited (137) 2 hours ago")) == nil
    assert Container.problem(container("exited", "Exited (2) 2 hours ago")) == :failed
    assert Container.problem(container("restarting", "Restarting (1) now")) == :crashing
    assert Container.problem(container("running", "Up 2 hours (unhealthy)")) == :unhealthy
    assert Container.problem(container("running", "Up 2 hours (healthy)")) == nil
  end

  test "web_port/1 prefers the port in the label" do
    ports = [port(6881, 6881), port(8080, 8081)]
    assert Container.web_port(container("running", "", ports)).host_port == 6881

    labeled =
      Container.new(%{
        container("running", "", ports).raw
        | "Labels" => %{"homeyard.web_port" => "8080"}
      })

    assert Container.web_port(labeled).host_port == 8081
  end

  test "web_port/1 uses the label for a container on the network of the machine" do
    raw = Map.put(container("running").raw, "HostConfig", %{"NetworkMode" => "host"})
    assert Container.web_port(Container.new(raw)) == nil

    labeled = Container.new(%{raw | "Labels" => %{"homeyard.web_port" => "8123"}})
    assert %{host_port: "8123", protocol: :tcp} = Container.web_port(labeled)
  end

  test "web_port/1 skips unpublished ports and ports of other services" do
    ssh = port(22, 2222)
    unpublished = %{"PrivatePort" => 80, "Type" => "tcp"}

    assert Container.web_port(container("running", "", [ssh, unpublished])) == nil

    assert %{host_port: 3000} =
             Container.web_port(container("running", "", [ssh, port(3000, 3000)]))
  end

  test "Stats.new/1 calculates usage from a Docker response" do
    cpu = fn total, system ->
      %{
        "cpu_usage" => %{"total_usage" => total},
        "system_cpu_usage" => system,
        "online_cpus" => 4
      }
    end

    stats = %{
      "cpu_stats" => cpu.(200, 2000),
      "precpu_stats" => cpu.(100, 1000),
      "memory_stats" => %{"usage" => 500, "stats" => %{"inactive_file" => 200}}
    }

    assert Stats.new(stats) == %Stats{cpu_percent: 40.0, memory: 300}

    # A container that isn't running
    assert Stats.new(%{"cpu_stats" => %{}, "precpu_stats" => %{}, "memory_stats" => %{}}) ==
             %Stats{cpu_percent: nil, memory: nil}
  end
end
