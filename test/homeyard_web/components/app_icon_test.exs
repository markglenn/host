defmodule HomeyardWeb.AppIconTest do
  use ExUnit.Case, async: true

  import HomeyardWeb.AppIcon

  test "identify/1 finds the app in an image name" do
    assert identify("jellyfin/jellyfin") == :jellyfin
    assert identify("ghcr.io/immich-app/immich-server:release@sha256:abc") == :immich
    assert identify("immich") == :immich
    assert identify("ghcr.io/immich-app/postgres:18") == nil
    assert identify("localhost:5000/gitea:1.22") == :gitea
    assert identify("postgres:18") == nil
    assert identify("example/jellyfin-exporter") == nil
  end
end
