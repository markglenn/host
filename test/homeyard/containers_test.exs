defmodule Homeyard.ContainersTest do
  # Not async, as the Docker socket is replaced for the whole app
  use ExUnit.Case

  import Homeyard.ContainersFixtures

  alias Homeyard.Containers
  alias Homeyard.Containers.Container
  alias Homeyard.Containers.Stats
  alias Homeyard.FakeDocker

  test "list_containers/0 returns all containers, also those that are stopped" do
    FakeDocker.start(fn "GET", "/containers/json?all=true" -> {200, [listed_container()]} end)

    assert [%Container{id: "abc", name: "web", image: "nginx:latest", status: "running"}] =
             Containers.list_containers()
  end

  test "fetch_containers/0 returns the containers" do
    FakeDocker.start(fn "GET", "/containers/json?all=true" -> {200, [listed_container()]} end)

    assert {:ok, [%Container{id: "abc"}]} = Containers.fetch_containers()
  end

  test "fetch_containers/0 returns an error when Docker has one" do
    FakeDocker.start(fn _, _ -> {500, %{"message" => "broken"}} end)

    assert {:error, %{"message" => "broken"}} = Containers.fetch_containers()
  end

  test "fetch_containers/0 returns an error when Docker is not running" do
    assert {:error, _reason} = Containers.fetch_containers()
  end

  test "get_container!/1 returns the container with given id" do
    FakeDocker.start(fn "GET", "/containers/abc/json" -> {200, inspected_container()} end)

    assert %Container{id: "abc", name: "web", status: "exited", exit_code: 2} =
             Containers.get_container!("abc")
  end

  test "list_stats/1 only has containers that are running and have stats" do
    FakeDocker.start(fn
      "GET", "/containers/abc/stats?stream=false" ->
        {200,
         %{
           "cpu_stats" => %{},
           "precpu_stats" => %{},
           "memory_stats" => %{"usage" => 500, "stats" => %{"inactive_file" => 200}}
         }}

      "GET", "/containers/gone/stats?stream=false" ->
        {404, %{"message" => "No such container"}}

      # Removed while it was measured
      "GET", "/containers/removed/stats?stream=false" ->
        {200, ""}
    end)

    containers =
      for {id, state} <- [
            {"abc", "running"},
            {"gone", "running"},
            {"removed", "running"},
            {"off", "exited"}
          ],
          do: Container.new(listed_container(%{"Id" => id, "State" => state}))

    assert %{"abc" => %Stats{memory: 300}} = stats = Containers.list_stats(containers)
    assert Map.keys(stats) == ["abc"]
    refute_received {:docker, _, "/containers/off" <> _}
  end
end
