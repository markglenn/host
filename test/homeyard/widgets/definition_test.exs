defmodule Homeyard.Widgets.DefinitionTest do
  use ExUnit.Case, async: true

  alias Homeyard.Widgets.Definition

  @valid %{
    "id" => "mine",
    "name" => "Mine",
    "description" => "Test",
    "size" => "small",
    "settings" => [
      %{"id" => "url", "label" => "Address", "type" => "url"},
      %{"id" => "key", "label" => "Key", "type" => "secret"}
    ],
    "fetch" => %{"url" => "{url}/api?key={key}", "headers" => %{"X-Key" => "{key}"}},
    "show" => %{"type" => "number", "value" => "a.0.b"}
  }

  defp parse(path, value), do: @valid |> put_in(path, value) |> Definition.parse()

  test "reads a definition" do
    assert {:ok, definition} = Definition.parse(@valid)
    assert definition.every == 60
    assert definition.headers == [{"x-key", "{key}"}]
    assert definition.show.value.path == ["a", "0", "b"]
    assert {:ok, %{every: 7200}} = parse(["fetch", "every"], "2h")
  end

  test "only lets a url setting decide which server is contacted" do
    for url <- ["{url}", "{url}?a={key}", "https://example.com", "http://a:80/{key}"] do
      assert {:ok, _} = parse(["fetch", "url"], url)
    end

    for url <- [
          "{key}/api",
          "{url}{key}/api",
          "{url}.example.com",
          "{url}@example.com/",
          "https://{key}/",
          "https://example.com{key}/",
          "https://user@example.com/",
          "https://example.com/{url}",
          "file:///etc/passwd",
          "https://example.com/#a",
          "https://example.com/a b",
          "https://example.com/a\nb",
          "{gone}/api",
          "",
          nil
        ] do
      assert {:error, _} = parse(["fetch", "url"], url), "allowed #{inspect(url)}"
    end
  end

  test "explains what is wrong" do
    assert {:error, "the widget can't have \"script\""} = parse(["script"], "x")
    assert {:error, "fetch can't have \"method\""} = parse(["fetch", "method"], "POST")
    assert {:error, "size must be" <> _} = parse(["size"], "huge")
    assert {:error, "id must be" <> _} = parse(["id"], "../x")
    assert {:error, "every must be" <> _} = parse(["fetch", "every"], "1s")
    assert {:error, "a header" <> _} = parse(["fetch", "headers"], %{"Host" => "x"})
    assert {:error, "the header" <> _} = parse(["fetch", "headers"], %{"X" => "a\r\nb: c"})
    assert {:error, "the header X uses {no}" <> _} = parse(["fetch", "headers"], %{"X" => "{no}"})
    assert {:error, "basic_auth" <> _} = parse(["fetch", "basic_auth"], "x")
    assert {:error, "show must have" <> _} = parse(["show"], nil)
    assert {:error, "a number can't have \"max\""} = parse(["show", "max"], 1)

    for {wrong, message} <- [
          {%{"type" => "progress"}, "max must have"},
          {%{"type" => "progress", "max" => 0}, "max must be more"},
          {%{"type" => "graph", "from" => "top"}, "from must be"},
          {%{"type" => "graph", "history" => []}, "history must have"},
          {%{"type" => "list"}, "items must be"},
          {%{"type" => "list", "items" => "a", "limit" => 99}, "limit must be"}
        ] do
      assert {:error, error} = parse(["show"], Map.put(wrong, "value", "a"))
      assert error =~ message
    end

    assert {:error, "the type of show" <> _} = parse(["show", "type"], "html")

    assert {:error, "the decimals" <> _} =
             parse(["show", "value"], %{"path" => "a", "decimals" => 9})

    assert {:error, "settings must have different" <> _} =
             parse(["settings"], List.duplicate(%{"id" => "a", "label" => "A"}, 2))

    assert {:error, "a must have a list" <> _} =
             parse(["settings"], [%{"id" => "a", "label" => "A", "type" => "choice"}])

    assert {:error, _} = Definition.parse("x")
  end

  test "all included widgets are valid" do
    ids = File.ls!(Application.app_dir(:homeyard, "priv/widgets"))
    assert Enum.sort(ids) == Enum.sort(Enum.map(Homeyard.Widgets.definitions(), & &1.id))
  end
end
