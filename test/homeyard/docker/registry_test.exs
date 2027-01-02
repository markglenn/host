defmodule Homeyard.Docker.RegistryTest do
  use ExUnit.Case, async: true

  alias Homeyard.Docker.Registry
  alias Homeyard.FakeService

  defp ref(url, name) do
    {:ok, ref} = Registry.parse(String.replace_prefix(url, "http://", "") <> name)
    ref
  end

  test "reads the names of images" do
    hub = "registry-1.docker.io"

    for {image, host, repo, tag} <- [
          {"postgres", hub, "library/postgres", "latest"},
          {"docker.io/postgres:18", hub, "library/postgres", "18"},
          {"owner/app:1.2", hub, "owner/app", "1.2"},
          {"ghcr.io/owner/app:v1", "ghcr.io", "owner/app", "v1"},
          {"localhost:5001/app", "localhost:5001", "app", "latest"}
        ] do
      assert Registry.parse(image) ==
               {:ok, %{host: host, repo: repo, tag: tag, pinned: false}}
    end

    assert {:ok, %{tag: "1.2", pinned: true}} = Registry.parse("app:1.2@sha256:abc")
    assert Registry.parse("not an image") == :error
  end

  test "gets a token when the registry wants one" do
    url =
      FakeService.start(fn conn ->
        port = conn.port

        case {conn.method, conn.request_path, Plug.Conn.get_req_header(conn, "authorization")} do
          {"GET", "/token", _} ->
            assert conn.query_string =~ "scope=repository"
            {200, %{token: "secret"}}

          {"HEAD", "/v2/owner/app/manifests/1", ["Bearer secret"]} ->
            {200, "", [{"docker-content-digest", "sha256:new"}]}

          {"HEAD", _path, []} ->
            {401, "",
             [
               {"www-authenticate",
                ~s(Bearer realm="http://127.0.0.1:#{port}/token",service="x",scope="repository:owner/app:pull")}
             ]}
        end
      end)

    assert Registry.digest(ref(url, "/owner/app:1")) == {:ok, "sha256:new"}
  end

  test "doesn't send a token over an insecure connection" do
    url =
      FakeService.start(fn _conn ->
        {401, "", [{"www-authenticate", ~s(Bearer realm="http://example.com/token")}]}
      end)

    assert Registry.digest(ref(url, "/app")) == {:error, :unavailable}
  end

  test "reads all pages of tags" do
    url =
      FakeService.start(fn conn ->
        if conn.query_string =~ "last=1.0",
          do: {200, %{tags: ["1.1"]}},
          else:
            {200, %{tags: ["1.0"]}, [{"link", ~s(</v2/app/tags/list?last=1.0&n=1>; rel="next")}]}
      end)

    assert Registry.tags(ref(url, "/app")) == {:ok, ["1.0", "1.1"]}
  end

  test "says why there is no answer" do
    for {status, reason} <- [{429, :rate_limited}, {404, :not_found}, {500, :unavailable}] do
      url = FakeService.start(fn _conn -> {status, ""} end)
      assert Registry.digest(ref(url, "/app")) == {:error, reason}
    end
  end
end
