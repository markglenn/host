defmodule Homeyard.Widgets.ScriptTest do
  use Homeyard.DataCase

  alias Homeyard.FakeService
  alias Homeyard.Widgets
  alias Homeyard.Widgets.Definition

  defp definition(script) do
    Definition.parse(
      %{
        "id" => "a",
        "name" => "A",
        "description" => "A",
        "size" => "small",
        "settings" => [
          %{"id" => "url", "label" => "Address", "type" => "url"},
          %{"id" => "password", "label" => "Password", "type" => "secret", "optional" => true}
        ],
        "fetch" => %{"url" => "{url}/base", "script" => "script.lua"},
        "show" => %{"type" => "number", "value" => "v"}
      },
      script
    )
  end

  defp run(script, url \\ "http://127.0.0.1:1") do
    {:ok, definition} = definition(script)
    settings = %{"url" => url, "password" => "p\"w"}
    {:ok, origin} = Widgets.origin(definition, settings)

    with {:ok, %{value: %{raw: raw}}} <- Widgets.check(definition, settings, origin), do: raw
  end

  test "makes requests to the approved server only" do
    test = self()

    url =
      FakeService.start(fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        header = Plug.Conn.get_req_header(conn, "x-a")
        send(test, {conn.method, conn.request_path, conn.query_string, header, body})
        {201, %{"list" => [1, nil, %{"v" => "é"}], "none" => nil}, [{"x-b", "c"}]}
      end)

    script = ~S"""
    local r = http.post("/x?q=" .. http.encode("a&b/"), {
      headers = {["X-A"] = 5}, json = {password = settings.password, list = {1, 2}, empty = {}}
    })
    http.get("/y")
    http.delete("//z")
    return {v = r.status .. r.headers["x-b"] .. r.json.list[3].v .. tostring(r.json.none) .. #r.body}
    """

    assert "201cénil" <> _ = run(script, url)
    assert_received {"POST", "/base/x", "q=a%26b%2F", ["5"], body}
    assert Jason.decode!(body) == %{"password" => "p\"w", "list" => [1, 2], "empty" => %{}}
    assert_received {"GET", "/base/y", "", [], ""}
    assert_received {"DELETE", "/base//z", "", [], ""}

    for path <- [
          "http://evil/",
          "@evil/",
          ".evil.com/",
          ":81/",
          "",
          "/a b",
          "/a\\nHost: x",
          "/#a"
        ] do
      assert {:error, "http.get needs a path" <> _} = run(~s|return http.get("#{path}")|, url)
    end

    assert {:error, "http.get needs a path" <> _} = run("return http.get()", url)

    for header <- [
          ~s(Host = "evil"),
          ~s(["Content-Length"] = 1),
          ~S(a = "b\r\nc: d"),
          ~s(["a b"] = "c")
        ] do
      script = "return http.get('/', {headers = {#{header}}})"
      assert {:error, "The script can't use the header" <> _} = run(script, url)
    end

    refute_received _
  end

  test "gives redirects to the script, without following them" do
    test = self()

    other =
      FakeService.start(fn _ ->
        send(test, :contacted)
        {200, "{}"}
      end)

    url = FakeService.start(fn _ -> {302, "", [{"location", other}]} end)
    assert run("return {v = http.get('/').status}", url) == 302
    refute_received :contacted
  end

  test "limits what is fetched" do
    url = FakeService.start(fn _ -> {200, "{}"} end)

    assert {:error, "The script makes more than 10 requests"} =
             run("for i = 1, 11 do http.get('/') end", url)

    large = FakeService.start(fn _ -> {200, String.duplicate("x", 1_100_000)} end)
    assert {:error, "The answer is too large"} = run("http.get('/')", large)
    assert {:error, "Can't reach http://127.0.0.1:1"} = run("http.get('/')")
  end

  test "explains what is wrong with a script" do
    assert {:error, "Wrong password"} = run(~s|error("Wrong password")|)

    assert {:error, "script.lua:2: attempt to index a nil" <> _} =
             run("local r = {}\nreturn r.a.b")

    assert {:error, "script.lua:1: " <> _} = run("error({})")
    assert {:error, "The answer has no v"} = run("return nil")
    assert {:error, "The answer has no v"} = run("return {v = print}")
    assert {:error, "The answer has no v"} = run(~S|return {v = "\255"}|)
    assert {:error, "script.lua:2: Expected expression"} = definition("x = 1\ny = = 2")
    assert {:error, "script must be" <> _} = definition(nil)
    assert {:error, "script.lua is too large"} = definition(String.duplicate(" ", 100_001))
  end

  test "can't reach the machine" do
    for code <- [
          ~s|os.execute("id")|,
          ~s|os.getenv("HOME")|,
          ~s|os.remove("/nonexistent")|,
          ~s|os.exit()|,
          ~s|io.open("/etc/passwd")|,
          ~s|io.lines("/etc/passwd")|,
          ~s|io.popen("id")|,
          ~s|require("os")|,
          ~s|loadfile("/etc/passwd")|,
          ~s|dofile("/etc/passwd")|,
          ~s|load("return 1")|
        ] do
      assert {:error, "script.lua" <> message} = run("return {v = #{code}}")
      assert message =~ ~r/sandboxed|nil value/, "#{code}: #{message}"
    end
  end

  test "is stopped when it does too much" do
    for script <- [
          "while true do end",
          "while true do pcall(function() while true do end end) end",
          "local function f() return 1 + f() end return f()",
          "local t = {} while true do t[#t + 1] = {} end",
          "local s = 'x' while true do s = s .. s end",
          "return #string.rep('x', 2000000000)",
          "local t = {} for i = 1, 100 do t[i] = string.rep('x', 10000000) end return table.concat(t)",
          "return string.gsub(string.rep('a', 100000), 'a', string.rep('b', 1000000))"
        ] do
      {time, result} = :timer.tc(fn -> run(script) end)
      assert {:error, _} = result, script
      assert time < 8_000_000, script
    end

    assert run("return {v = 1}") == 1
  end

  describe "Pi-hole" do
    defp pi_hole(stats, password \\ "secret") do
      test = self()

      url =
        FakeService.start(fn conn ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          sid = Plug.Conn.get_req_header(conn, "x-ftl-sid")
          send(test, {conn.method, conn.request_path, sid})

          case {conn.method, conn.request_path, sid} do
            {"POST", "/api/auth", _} ->
              if Jason.decode!(body) == %{"password" => "secret"},
                do: {200, %{"session" => %{"valid" => true, "sid" => "a+b="}}},
                else: {401, %{"session" => %{"valid" => false, "sid" => nil}}}

            {"GET", "/api/stats/summary", ["a+b="]} ->
              stats

            {"DELETE", "/api/auth", ["a+b="]} ->
              {204, ""}

            _ ->
              {401, %{}}
          end
        end)

      definition = Widgets.definition("pi-hole")

      {:ok, settings, origin} =
        Widgets.validate(definition, %{"url" => url, "password" => password})

      Widgets.check(definition, settings, origin)
    end

    @stats %{"queries" => %{"blocked" => 12, "total" => 34}}

    test "logs in and out" do
      assert {:ok, %{value: %{raw: 12}, detail: %{raw: 34}}} = pi_hole({200, @stats})
      assert_received {"DELETE", "/api/auth", _}

      assert {:error, "This isn't a Pi-hole" <> _} = pi_hole({500, ""})
      assert_received {"DELETE", "/api/auth", _}
    end

    test "explains a wrong or missing password" do
      assert {:error, "Pi-hole didn't accept the password"} = pi_hole({200, @stats}, "wrong")
      assert_received {"POST", "/api/auth", []}
      refute_received {"GET", _, _}
      assert {:error, "Pi-hole needs a password"} = pi_hole({200, @stats}, "")
      refute_received {"POST", _, _}
    end

    test "keeps the password when it is left empty, but not for another address" do
      definition = Widgets.definition("pi-hole")
      new = %{"url" => "http://pi", "password" => ""}
      assert {:ok, %{"password" => ""} = settings, origin} = Widgets.validate(definition, new)

      instance = %Widgets.Instance{
        id: "w-1",
        kind: "pi-hole",
        title: "P",
        settings: settings,
        origin: origin
      }

      assert {:ok, %{"password" => ""}, _} =
               Widgets.validate(definition, %{new | "url" => "http://b"}, instance)

      instance = put_in(instance.settings["password"], "secret")
      assert {:ok, %{"password" => "secret"}, _} = Widgets.validate(definition, new, instance)

      assert {:error, "Fill in Password again" <> _} =
               Widgets.validate(definition, %{new | "url" => "http://b"}, instance)
    end
  end
end
