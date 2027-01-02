defmodule Homeyard.Alerts.TrackerTest do
  use ExUnit.Case, async: true

  import Homeyard.ContainersFixtures

  alias Homeyard.Alerts.Alert
  alias Homeyard.Alerts.Tracker
  alias Homeyard.Containers.Container

  @labels %{"com.docker.compose.project" => "shop", "com.docker.compose.service" => "web"}

  defp container(state, status, attrs \\ %{}),
    do:
      %{"State" => state, "Status" => status}
      |> Map.merge(attrs)
      |> listed_container()
      |> Container.new()

  defp running, do: container("running", "Up 1 second")
  defp failed, do: container("exited", "Exited (1) 1 second ago")

  # Goes through what is seen at each number of seconds, and returns what it says
  defp run(steps, tracker \\ nil) do
    # What was there from the start is known
    tracker = tracker || elem(Tracker.update(Tracker.new([]), [], at(-100)), 0)

    {_tracker, events} =
      Enum.reduce(steps, {tracker, []}, fn step, {tracker, events} ->
        {second, containers, opts} =
          case step do
            {second, containers} -> {second, containers, []}
            step -> step
          end

        {tracker, new} = Tracker.update(tracker, List.wrap(containers), at(second), opts)
        {tracker, events ++ Enum.map(new, fn {kind, alert} -> {second, kind, alert} end)}
      end)

    events
  end

  defp at(second), do: DateTime.add(~U[2027-01-01 12:00:00Z], second)

  test "tells once about a failed container, and when it works again" do
    assert [{5, :started, started}, {75, :ended, ended}] =
             run([
               {0, failed()},
               {5, failed()},
               {10, failed()},
               {15, running()},
               {60, running()},
               {75, running()},
               {90, running()}
             ])

    assert %{problem: :failed, exit_code: 1, name: "web", ended_at: nil} = started
    assert ended.id == started.id
    assert ended.works
    assert ended.ended_at == at(15)
  end

  test "ignores a crash that happens once" do
    assert [] =
             run([
               {0, container("restarting", "Restarting (1) 1 second ago")},
               {15, running()},
               {30, running()},
               {80, running()}
             ])
  end

  test "tells about one that keeps crashing, also when it was never seen while it was down" do
    died = [died: ["abc"]]

    assert [{30, :started, %{problem: :crashing}}] =
             run([{0, running(), died}, {15, running()}, {30, running(), died}, {45, running()}])

    # Once, and again after it worked for a while
    assert [] =
             run([{0, running(), died}, {15, running()}, {75, running()}, {100, running(), died}])
  end

  test "ignores what was stopped or is changed by Homeyard" do
    assert [] = run([{0, failed(), stopped: ["abc"]}, {30, failed(), stopped: ["abc"]}])
    assert [] = run([{0, failed(), busy: ["abc"]}, {30, failed(), busy: ["abc"]}])

    assert [] =
             run([
               {0, container("exited", "Exited (0) 1 second ago")},
               {30, container("exited", "Exited (143) 1 second ago")}
             ])
  end

  test "ends without saying that it works when it is stopped or removed" do
    for steps <- [
          [{20, failed(), stopped: ["abc"]}],
          [{20, []}, {90, []}]
        ] do
      assert [{5, :started, _}, {_, :ended, %{works: false}}] =
               run([{0, failed()}, {5, failed()}] ++ steps)
    end
  end

  test "waits for the health check" do
    unhealthy = container("running", "Up 2 minutes (unhealthy)")
    starting = container("running", "Up 1 second (health: starting)")
    healthy = container("running", "Up 2 minutes (healthy)")

    assert [{0, :started, %{problem: :unhealthy, exit_code: nil}}, {170, :ended, %{works: true}}] =
             run([{0, unhealthy}, {20, starting}, {90, starting}, {110, healthy}, {170, healthy}])
  end

  test "follows a service to its new container" do
    old = container("exited", "Exited (1) 1 second ago", %{"Labels" => @labels})
    new = container("running", "Up 1 second", %{"Id" => "new", "Labels" => @labels})

    assert [{5, :started, _}, {80, :ended, %{works: true, key: "shop/web/1"}}] =
             run([{0, old}, {5, old}, {10, []}, {20, new}, {80, new}])
  end

  test "knows after a restart of Homeyard what it told, and leaves old problems alone" do
    open = %Alert{id: "one", key: "web", name: "web", problem: :failed, started_at: at(-500)}
    assert [] = run([{0, failed()}, {30, failed()}], Tracker.new([open]))

    assert [{70, :ended, %{id: "one"}}] =
             run([{0, running()}, {70, running()}], Tracker.new([open]))

    # Days ago, and then it was started again
    assert [{100, :started, _}] =
             run(
               [{0, failed()}, {30, failed()}, {60, running()}, {90, failed()}, {100, failed()}],
               Tracker.new([])
             )
  end
end
