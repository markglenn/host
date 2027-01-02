defmodule Homeyard.Apps.ImageVersionTest do
  use ExUnit.Case, async: true

  alias Homeyard.Apps.ImageVersion

  test "finds the newest version that is written the same way" do
    tags = ~w(latest 1 1.9 1.9.0 1.10.2 1.10.1 v1.11.0 1.12.0-rc1 1.12.0-alpine 2024.1.0 nightly)
    assert ImageVersion.newest("app", "1.9.0", tags) == "1.10.2"
    assert ImageVersion.newest("app", "1.9", tags) == nil
    assert ImageVersion.newest("app", "1.10.2", tags) == nil
    assert ImageVersion.newest("app", "v1.2.0", tags) == "v1.11.0"
    assert ImageVersion.newest("app", "1.0.0-alpine", tags) == "1.12.0-alpine"
    assert ImageVersion.newest("app", "2023.12.1", tags) == "2024.1.0"
  end

  test "compares the numbers of packagers last" do
    tags = ~w(4.0.9-ls9 4.0.9-ls12 4.1.0-ls1 4.1.0)
    assert ImageVersion.newest("app", "4.0.9-ls9", Enum.take(tags, 2)) == "4.0.9-ls12"
    assert ImageVersion.newest("app", "4.0.9-ls9", tags) == "4.1.0-ls1"
  end

  test "keeps databases at their major version" do
    tags = ~w(18.6 18.7 19.1)
    assert ImageVersion.newest("library/postgres", "18.6", tags) == "18.7"
    assert ImageVersion.newest("library/app", "18.6", tags) == "19.1"
    assert ImageVersion.major?("18.6", "19.1")
    refute ImageVersion.major?("18.6", "18.7")
  end

  test "has nothing for tags that move" do
    for tag <- ~w(latest 18 stable main-1.2), do: refute(ImageVersion.version?(tag))
    assert ImageVersion.newest("app", "latest", ~w(1.0.0)) == nil
  end
end
