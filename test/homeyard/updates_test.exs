defmodule Homeyard.UpdatesTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Homeyard.FakeService
  alias Homeyard.Updates

  # Looks for a release as version 0.2.0
  defp check(status, body) do
    url = FakeService.start(fn _conn -> {status, body} end)
    opts = [name: nil, url: url, version: "0.2.0"]
    server = start_supervised!({Updates, opts}, id: System.unique_integer())
    {Updates.check(server), Updates.available(server)}
  end

  test "finds a newer release" do
    assert check(200, %{tag_name: "v0.10.0"}) ==
             {:ok,
              %{
                version: "0.10.0",
                url: "https://github.com/homeyardapp/homeyard/releases/tag/v0.10.0"
              }}
  end

  test "ignores the same, older and unfinished ones" do
    for version <- ~w(0.2.0 0.1.9 0.3.0-rc.1),
        do: assert(check(200, %{tag_name: "v" <> version}) == {:ok, nil})

    # There is no release yet
    assert check(404, %{message: "Not Found"}) == {:ok, nil}
  end

  test "says when it can't be checked" do
    for {status, body} <- [{403, ""}, {200, "x"}, {200, %{tag_name: "latest"}}] do
      assert capture_log(fn -> assert {{:error, _}, nil} = check(status, body) end) =~ "newer"
    end
  end
end
