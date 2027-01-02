defmodule Homeyard.AlertsTest do
  use Homeyard.DataCase, async: false

  import Homeyard.ContainersFixtures

  alias Homeyard.Alerts
  alias Homeyard.Alerts.Alert
  alias Homeyard.Alerts.Channel
  alias Homeyard.FakeDocker
  alias Homeyard.FakeService

  defp service(answer \\ fn _count -> {200, %{}} end) do
    test = self()
    {:ok, count} = Agent.start_link(fn -> 0 end)

    FakeService.start(fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:sent, conn.request_path, conn.req_headers, Jason.decode!(body)})
      answer.(Agent.get_and_update(count, &{&1 + 1, &1 + 1}))
    end)
  end

  defp alert(attrs \\ %{}) do
    Map.merge(
      %Alert{
        id: Ecto.UUID.generate(),
        key: "web",
        container_id: "abc",
        name: "Web",
        problem: :crashing,
        exit_code: 1,
        started_at: ~U[2027-01-01 10:00:00Z]
      },
      attrs
    )
  end

  test "checks addresses" do
    for url <- [
          "",
          "ntfy.sh/topic",
          "ftp://ntfy.sh/topic",
          "https://ntfy.sh",
          "https://ntfy.sh/a b"
        ] do
      assert {:error, _} = Alerts.put_channel(%Channel{kind: :ntfy, url: url})
    end

    assert {:error, _} = Alerts.put_channel(%Channel{kind: :webhook, url: "javascript:x"})

    assert {:error, _} =
             Alerts.put_channel(%Channel{kind: :webhook, url: "https://a.b", token: "x\r\ny: z"})

    assert Alerts.channel() == nil
  end

  test "keeps a token only for the same server" do
    :ok = Alerts.put_channel(%Channel{kind: :ntfy, url: "https://ntfy.sh/one", token: "secret"})
    :ok = Alerts.put_channel(%Channel{kind: :ntfy, url: " https://ntfy.sh/two "})
    assert %{url: "https://ntfy.sh/two", token: "secret"} = Alerts.channel()
    :ok = Alerts.put_channel(%Channel{kind: :ntfy, url: "https://example.com/two"})
    assert %{token: ""} = Alerts.channel()
    :ok = Alerts.put_channel(nil)
    assert Alerts.channel() == nil
  end

  test "sends to a topic of ntfy" do
    url = service()
    page = "https://host.home:5000"
    :ok = Alerts.put_channel(%Channel{kind: :ntfy, url: url <> "/sub/topic", page: page})
    assert :ok = Alerts.deliver({:started, alert()}, [])
    assert_receive {:sent, "/sub", headers, body}
    refute List.keyfind(headers, "authorization", 0)

    assert %{
             "topic" => "topic",
             "title" => "Web keeps crashing",
             "message" => "Docker keeps restarting it. Its last exit code was 1.",
             "priority" => 4,
             "click" => "https://host.home:5000/manage/abc"
           } = body
  end

  test "sends to a webhook" do
    url = service()
    page = "http://localhost:5000"
    :ok = Alerts.put_channel(%Channel{kind: :webhook, url: url <> "/hook?a=b", page: page})
    ended = alert(%{ended_at: ~U[2027-01-01 12:30:00Z], works: true})
    assert :ok = Alerts.deliver({:ended, ended}, [])
    assert_receive {:sent, "/hook", _headers, body}

    assert %{
             "event" => "works",
             "app" => "Web",
             "problem" => "crashing",
             "title" => "Web works again",
             "message" => "The problem lasted 2 hours.",
             "time" => "2027-01-01T12:30:00Z",
             "link" => nil
           } = body
  end

  @tag :capture_log
  test "tries again, and says when it didn't work" do
    url = service(fn count -> if count == 2, do: {200, %{}}, else: {500, %{}} end)
    :ok = Alerts.put_channel(%Channel{kind: :webhook, url: url})
    assert :ok = Alerts.deliver({:started, alert()}, [0])
    assert Alerts.error() == nil
    assert {:error, _} = Alerts.deliver({:started, alert()}, [0])
    assert Alerts.error() =~ "answered with error 500"
    for _ <- 1..4, do: assert_receive({:sent, _, _, _})
  end

  test "keeps the last problems" do
    for _ <- 1..60, do: Alerts.save(alert())
    last = alert(%{id: "last"})
    Alerts.save(last)
    assert [^last | _] = alerts = Alerts.list()
    assert length(alerts) == 50
    Alerts.save(%{last | ended_at: ~U[2027-01-01 12:30:00Z]})
    assert [%{id: "last", ended_at: ~U[2027-01-01 12:30:00Z]} | _] = alerts = Alerts.list()
    assert length(alerts) == 50
  end

  test "watches the containers" do
    url = service()
    :ok = Alerts.put_channel(%Channel{kind: :webhook, url: url})
    Alerts.subscribe()
    {:ok, status} = Agent.start_link(fn -> "Up 1 minute" end)

    FakeDocker.start(fn "GET", "/containers/json" <> _ ->
      {200, [listed_container(%{"Status" => Agent.get(status, & &1)})]}
    end)

    watcher = start_supervised!({Homeyard.Alerts.Watcher, watch: true, waits: []})
    :sys.get_state(watcher)
    assert Alerts.list() == []

    Agent.update(status, fn _ -> "Up 2 minutes (unhealthy)" end)
    send(watcher, :check)
    assert_receive :alerts_changed
    assert_receive {:sent, "/", _, %{"event" => "problem", "title" => "web isn't healthy"}}
    assert [%{problem: :unhealthy, ended_at: nil}] = Alerts.list()

    # It isn't told again, also not after a restart of Homeyard
    send(watcher, :check)
    :sys.get_state(watcher)
    stop_supervised!(Homeyard.Alerts.Watcher)
    watcher = start_supervised!({Homeyard.Alerts.Watcher, watch: true, waits: []})
    :sys.get_state(watcher)
    refute_receive {:sent, _, _, _}, 100
    assert [_] = Alerts.list()
  end
end
