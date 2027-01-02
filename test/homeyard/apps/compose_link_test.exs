defmodule Homeyard.Apps.ComposeLinkTest do
  use ExUnit.Case, async: true

  alias Homeyard.Apps.ComposeLink
  alias Homeyard.FakeService

  defp urls(link), do: link |> URI.parse() |> ComposeLink.urls()

  test "knows where the file of a page is" do
    raw = "https://raw.githubusercontent.com/me/shop"

    assert urls("https://github.com/me/shop/blob/v1.2/docker/compose.yml") ==
             [raw <> "/v1.2/docker/compose.yml"]

    assert [first | _] = urls("https://github.com/me/shop")
    assert first == raw <> "/HEAD/compose.yaml"

    assert (raw <> "/main/deploy/docker-compose.yml") in urls(
             "https://github.com/me/shop/tree/main/deploy"
           )

    assert urls("https://gist.github.com/me/abc") == ["https://gist.github.com/me/abc/raw"]

    assert urls("https://gitlab.com/me/shop/-/blob/main/compose.yml") ==
             ["https://gitlab.com/me/shop/-/raw/main/compose.yml"]

    assert urls("https://codeberg.org/me/shop/src/branch/main/compose.yml") ==
             ["https://codeberg.org/me/shop/raw/branch/main/compose.yml"]

    assert urls("https://example.com/compose.yml?a=1") == ["https://example.com/compose.yml?a=1"]
  end

  test "gets the file, and a name for the app" do
    url =
      FakeService.start(fn conn ->
        case conn.request_path do
          "/me/my-shop/raw/branch/main/compose.yml" -> {200, "services: {}"}
          "/old/compose.yml" -> {302, "", [{"location", "/new/compose.yml"}]}
          "/new/compose.yml" -> {200, "\uFEFFservices: {}"}
        end
      end)

    assert {:ok, %{text: "services: {}", name: "My Shop"}} =
             ComposeLink.fetch(" #{url}/me/my-shop/src/branch/main/compose.yml ")

    assert {:ok, %{text: "services: {}", name: "Old"}} =
             ComposeLink.fetch(url <> "/old/compose.yml#top")
  end

  test "says why there is no file" do
    url =
      FakeService.start(fn conn ->
        case conn.request_path do
          "/page" -> {200, "<!DOCTYPE html><p>Hi"}
          "/large" -> {200, String.duplicate("a", 300_000)}
          "/binary" -> {200, <<0, 255>>}
          "/loop" -> {302, "", [{"location", "/loop"}]}
          "/file" -> {302, "", [{"location", "file:///etc/passwd"}]}
          "/broken" -> {500, ""}
          _ -> {404, ""}
        end
      end)

    for {path, reason} <- [
          {"/page", "web page"},
          {"/large", "too large"},
          {"/binary", "text file"},
          {"/loop", "keeps leading"},
          {"/file", "isn't secure"},
          {"/broken", "error 500"},
          {"/gone", "nothing at that link"}
        ] do
      assert {:error, message} = ComposeLink.fetch(url <> path)
      assert message =~ reason
    end

    for link <- ["", "file:///etc/passwd", "ftp://example.com/a", "not a link"],
        do: assert({:error, "This isn't a link" <> _} = ComposeLink.fetch(link))

    assert {:error, "Homeyard can't reach 127.0.0.1"} = ComposeLink.fetch("http://127.0.0.1:1/a")
  end
end
