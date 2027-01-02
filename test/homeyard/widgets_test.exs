defmodule Homeyard.WidgetsTest do
  use Homeyard.DataCase

  import ExUnit.CaptureLog

  alias Homeyard.FakeService
  alias Homeyard.Settings
  alias Homeyard.Widgets
  alias Homeyard.Widgets.Definition
  alias Homeyard.Widgets.Poller
  alias Homeyard.Widgets.Request

  @stats %{"num_blocked_filtering" => 12_345, "num_dns_queries" => 99_000}

  defp adguard, do: Widgets.definition("adguard-home")
  defp input(url), do: %{"url" => url, "user" => "me", "password" => "p:w%"}

  defp check(url) do
    {:ok, settings, origin} = Widgets.validate(adguard(), input(url))
    Widgets.check(adguard(), settings, origin)
  end

  defp save(url, attrs \\ %{}) do
    {:ok, settings, origin} = Widgets.validate(adguard(), input(url))

    %{kind: "adguard-home", title: "Ads", settings: settings, origin: origin}
    |> Map.merge(attrs)
    |> Widgets.save({:error, "not yet"})
  end

  test "fetches with the login, below the path of the address" do
    test = self()

    url =
      FakeService.start(fn conn ->
        send(
          test,
          {:request, conn.method, conn.request_path, Plug.BasicAuth.parse_basic_auth(conn)}
        )

        {200, @stats}
      end)

    assert {:ok, %{value: %{raw: 12_345}, label: "blocked", detail: %{raw: 99_000}}} =
             check(url <> "/adguard/")

    assert_received {:request, "GET", "/adguard/control/stats", {"me", "p:w%"}}
  end

  test "explains what went wrong" do
    respond = fn answer -> check(FakeService.start(fn _ -> answer end)) end

    assert {:error, "http://127.0.0.1:" <> message} = respond.({401, ""})
    assert message =~ "didn't accept the login"
    assert {:error, message} = respond.({500, ""})
    assert message =~ "error 500"
    assert {:error, "The answer isn't JSON" <> _} = respond.({200, "<html>"})
    assert {:error, "The answer has no num_blocked_filtering"} = respond.({200, %{}})
    assert {:error, "The answer has no" <> _} = respond.({200, [1]})
    assert {:error, "The answer is too large"} = respond.({200, String.duplicate(" ", 1_100_000)})
    assert {:error, "Can't reach http://127.0.0.1:1"} = check("http://127.0.0.1:1")
  end

  test "doesn't go anywhere that isn't approved" do
    test = self()
    other = FakeService.start(fn _ -> {200, tap(@stats, fn _ -> send(test, :contacted) end)} end)
    url = FakeService.start(fn _ -> {302, "", [{"location", other}]} end)

    assert {:error, message} = check(url)
    assert message =~ "redirects"

    {:ok, settings, _origin} = Widgets.validate(adguard(), input(other))
    assert {:error, "The address has changed" <> _} = Widgets.check(adguard(), settings, url)
    refute_received :contacted
  end

  test "settings can't change more than their own part of the address" do
    {:ok, definition} =
      Definition.parse(%{
        "id" => "a",
        "name" => "A",
        "description" => "A",
        "size" => "small",
        "settings" => [
          %{"id" => "url", "label" => "U", "type" => "url"},
          %{"id" => "city", "label" => "C"}
        ],
        "fetch" => %{"url" => "{url}/{city}?q={city}"},
        "show" => %{"type" => "number", "value" => "v"}
      })

    test = self()

    url =
      FakeService.start(fn conn ->
        send(test, {:request, conn.request_path, conn.query_string})
        {200, %{v: 1}}
      end)

    city = "../x?a=1&b={url}#c"
    {:ok, settings, origin} = Widgets.validate(definition, %{"url" => url, "city" => city})
    assert {:ok, _} = Request.run(definition, settings, origin)
    encoded = "..%2Fx%3Fa%3D1%26b%3D%7Burl%7D%23c"
    assert_received {:request, "/" <> ^encoded, "q=" <> ^encoded}
  end

  test "checks the settings" do
    validate = fn id, input -> Widgets.validate(Widgets.definition(id), input) end
    weather = %{"latitude" => "52,5", "longitude" => " -13 ", "unit" => "celsius"}

    assert {:ok, %{"latitude" => "52.5", "longitude" => "-13"}, "https://api.open-meteo.com"} =
             validate.("weather", weather)

    assert {:error, "Latitude must be a number"} =
             validate.("weather", %{weather | "latitude" => "1&a=2"})

    assert {:error, "Fill in Longitude"} = validate.("weather", %{weather | "longitude" => " "})
    assert {:error, "Choose" <> _} = validate.("weather", %{weather | "unit" => "kelvin"})

    assert {:ok, %{"url" => "http://nas:3000"}, "http://nas:3000"} =
             validate.("adguard-home", input("nas:3000/"))

    for url <- ["ftp://nas", "http://", "http://me@nas", "http://nas/?a", "http://nas/#a", "a b"] do
      assert {:error, "Address must be" <> _} = validate.("adguard-home", input(url))
    end

    assert {:error, _} = validate.("adguard-home", %{input("nas") | "user" => "a\r\nb"})

    assert {:error, "Fill in Password"} =
             validate.("adguard-home", %{input("nas") | "password" => ""})
  end

  test "only keeps a password for the address it was meant for" do
    instance = save("http://nas:3000")
    empty = fn url -> %{input(url) | "password" => ""} end

    assert {:ok, %{"password" => "p:w%"}, _} =
             Widgets.validate(adguard(), empty.("http://nas:3000/sub"), instance)

    assert {:error, "Fill in Password again" <> _} =
             Widgets.validate(adguard(), empty.("http://nas:3001"), instance)

    refute inspect(instance) =~ "p:w%"
  end

  test "keeps passwords out of the log" do
    level = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: level) end)

    log =
      capture_log(fn ->
        save("http://nas:3000")
        Settings.put("other", "seen")
      end)

    assert log =~ "seen"
    refute log =~ "p:w%"
  end

  test "takes values out of the data" do
    value = %{
      path: ["a", "1", "b"],
      format: :plain,
      decimals: nil,
      before: "",
      after: "",
      names: %{"3" => "Three"}
    }

    show = fn b, value ->
      Request.show(%{type: :number, value: value, label: nil, detail: nil}, %{
        "a" => [0, %{"b" => b}]
      })
    end

    assert {:ok, %{value: %{raw: "Three"}}} = show.(3, value)
    assert {:ok, %{value: %{raw: false}}} = show.(false, value)
    assert {:ok, %{value: %{raw: text}}} = show.(String.duplicate("x", 999), value)
    assert String.length(text) == 200

    for wrong <- [nil, %{}, [], ""], do: assert({:error, _} = show.(wrong, value))
    assert {:error, _} = show.(3, %{value | path: ["a", "x", "b"]})
    assert {:error, _} = show.(3, %{value | path: ["a", "1", "b", "c"]})
  end

  defp show(show, data) do
    {:ok, definition} =
      Definition.parse(%{
        "id" => "a",
        "name" => "A",
        "description" => "A",
        "size" => "wide",
        "fetch" => %{"url" => "http://a"},
        "show" => show
      })

    Request.show(definition.show, data)
  end

  test "shows progress" do
    show = %{"type" => "progress", "value" => "used", "max" => "size"}
    assert {:ok, %{percent: 25.0, max: %{raw: 8}}} = show(show, %{"used" => 2, "size" => 8})
    assert {:ok, %{percent: 100.0}} = show(show, %{"used" => 9, "size" => 8})
    assert {:ok, %{percent: +0.0}} = show(show, %{"used" => -1, "size" => 8})
    assert {:ok, %{percent: 2.0, max: nil}} = show(%{show | "max" => 100}, %{"used" => 2})

    assert {:error, "size isn't a number above 0" <> _} = show(show, %{"used" => 2, "size" => 0})
    assert {:error, "size isn't" <> _} = show(show, %{"used" => 2})
    assert {:error, "used isn't a number" <> _} = show(show, %{"used" => "2", "size" => 8})
  end

  test "shows a graph" do
    show = %{"type" => "graph", "value" => "now", "history" => "past", "from" => "lowest"}

    assert {:ok, %{history: [1, 2.5], number: 3, from: :lowest}} =
             show(show, %{"now" => 3, "past" => [1, nil, 2.5, "x"]})

    assert {:ok, %{history: history}} = show(show, %{"now" => 3, "past" => Enum.to_list(1..1001)})
    assert length(history) in 100..200
    assert {:ok, %{history: []}} = show(show, %{"now" => 3, "past" => []})
    assert {:error, "The answer has no past"} = show(show, %{"now" => 3})

    nested = %{show | "history" => %{"path" => "past", "value" => "v.0"}}
    assert {:ok, %{history: [7]}} = show(nested, %{"now" => 3, "past" => [%{"v" => [7]}, 1]})
    assert {:ok, %{history: nil}} = show(Map.delete(show, "history"), %{"now" => 3})
  end

  test "shows a list" do
    show = %{
      "type" => "list",
      "items" => "top",
      "value" => "@key",
      "detail" => "@value",
      "limit" => 2
    }

    raw = fn {:ok, %{items: items}} ->
      for i <- items, do: {i.value.raw, i.detail && i.detail.raw}
    end

    top = [%{"a.com" => 3}, "x", %{"b" => 1, "c" => 2}, %{"d.com" => nil}, %{"e.com" => 1}]
    assert raw.(show(show, %{"top" => top})) == [{"a.com", 3}, {"d.com", nil}]
    assert {:ok, %{items: [], empty: "Nothing here"}} = show(show, %{"top" => []})
    assert {:error, "The answer has no top"} = show(show, %{"top" => %{}})

    whole = %{"type" => "list", "items" => "@item", "value" => "@item"}
    assert raw.(show(whole, ["a", 2])) == [{"a", nil}, {2, nil}]
  end

  @tag :tmp_dir
  test "remembers the values of a graph without a history", %{tmp_dir: dir} do
    Application.put_env(:homeyard, :widgets_dir, dir)
    on_exit(fn -> Application.delete_env(:homeyard, :widgets_dir) end)
    path = Path.join(dir, "remembered")
    File.mkdir_p!(path)

    File.write!(Path.join(path, "widget.yml"), """
    id: remembered
    name: Remembered
    description: Test
    size: small
    settings: [{id: url, label: Address, type: url}]
    fetch: {url: "{url}", every: 10s}
    show: {type: graph, value: v}
    """)

    counter = :counters.new(1, [])

    url =
      FakeService.start(fn _ ->
        :counters.add(counter, 1, 1)
        {200, %{v: :counters.get(counter, 1)}}
      end)

    Poller.watch()
    attrs = %{kind: "remembered", title: "R", settings: %{"url" => url}, origin: url}

    checked =
      {:ok,
       %{
         type: :graph,
         value: %{raw: 0},
         number: 0,
         history: nil,
         label: nil,
         detail: nil,
         from: :zero
       }}

    %{id: id} = Widgets.save(attrs, checked)
    due(id)
    assert_receive {:widgets_changed, %{^id => %{shown: %{history: [0, 1]}}}}, 1000
    due(id)
    assert_receive {:widgets_changed, %{^id => %{shown: %{history: [0, 1, 2]}}}}, 1000

    # After nobody looked for a while
    :sys.replace_state(Poller, fn state ->
      update_in(state.widgets[id].points, &Enum.map(&1, fn {at, v} -> {at - 31_000, v} end))
    end)

    due(id)
    assert_receive {:widgets_changed, %{^id => %{shown: %{history: [3]}}}}, 1000
  end

  test "fetches once for all pages, and keeps the data when it fails" do
    test = self()
    {:ok, status} = Agent.start_link(fn -> 200 end)

    url =
      FakeService.start(fn _ ->
        send(test, :fetched)
        {Agent.get(status, & &1), @stats}
      end)

    {:ok, settings, origin} = Widgets.validate(adguard(), input(url))
    attrs = %{kind: "adguard-home", title: "Ads", settings: settings, origin: origin}

    %{id: id} =
      Widgets.save(attrs, {:ok, %{type: :number, value: %{raw: 1}, label: nil, detail: nil}})

    # What was checked just now isn't fetched again
    assert %{^id => %{title: "Ads", shown: %{value: %{raw: 1}}, error: nil}} = Poller.watch()
    refute_receive :fetched, 100

    # Other settings start over
    settings = %{settings | "user" => "other"}

    # It has to be there first, as it would fetch settings that are saved at that moment
    task =
      Task.async(fn ->
        Poller.watch()
        send(test, :watching)
        Process.sleep(:infinity)
      end)

    assert_receive :watching, 1000
    Widgets.save(Map.merge(attrs, %{id: id, settings: settings}), {:error, "Oops"})
    assert %{^id => %{shown: nil, error: "Oops"}} = Poller.views()

    Agent.update(status, fn _ -> 500 end)
    due(id)
    assert_receive :fetched, 1000
    refute_receive :fetched, 100
    assert %{^id => %{error: error}} = Poller.views()
    assert error =~ "error 500"

    Agent.update(status, fn _ -> 200 end)
    due(id)

    assert_receive {:widgets_changed, %{^id => %{shown: %{value: %{raw: 12_345}}, error: nil}}},
                   1000

    Agent.update(status, fn _ -> 500 end)
    due(id)

    assert_receive {:widgets_changed,
                    %{^id => %{shown: %{value: %{raw: 12_345}}, error: "http" <> _}}},
                   1000

    Task.shutdown(task, :brutal_kill)
    Widgets.delete(id)
    assert Poller.views() == %{}
    assert_receive {:widgets_changed, views} when views == %{}
  end

  # Without waiting for the time that is in the definition
  defp due(id) do
    %{widgets: %{^id => %{timer: {ref, _}}}} = :sys.get_state(Poller)
    send(Poller, {:due, id, ref})
  end

  test "doesn't fetch when no page is open" do
    test = self()
    save(FakeService.start(fn _ -> {200, tap(@stats, fn _ -> send(test, :fetched) end)} end))
    Poller.views()
    refute_receive :fetched, 100
  end

  test "ignores what it can't read" do
    Settings.put("widgets", ~s([{"id": "w-1"}, 3]))
    assert Widgets.list() == []
    Settings.put("widgets", ~s({}))
    assert Widgets.list() == []

    save("http://nas", %{kind: "gone", id: "w-2"})
    assert %{"w-2" => %{error: "This kind of widget is gone"}} = Poller.views()
    assert Widgets.definition("../themes/dusk") == nil
    assert capture_log(fn -> Poller.watch() end) == ""
  end
end
