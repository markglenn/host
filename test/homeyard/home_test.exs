defmodule Homeyard.HomeTest do
  use Homeyard.DataCase

  alias Homeyard.Home

  @default %{main: ["clock", "apps"], side: ["storage", "cpu", "memory", "attention"]}

  test "moves widgets within and between the areas" do
    assert Home.layout() == @default
    assert Home.unused(@default) == []

    assert %{side: ["cpu", "memory", "storage", "attention"]} = Home.move("storage", :side, 2)

    assert %{main: ["clock", "cpu", "apps"], side: ["memory", "storage", "attention"]} =
             Home.move("cpu", :main, 1)

    assert Home.layout().main == ["clock", "cpu", "apps"]
    assert %{main: ["cpu", "clock", "apps"]} = Home.shift("cpu", :up)
    assert %{main: ["cpu", "clock", "apps"]} = Home.shift("cpu", :up)
    assert %{main: ["clock", "cpu", "apps"]} = Home.shift("cpu", :down)
    assert %{main: ["clock", "apps"], side: [_, _, _, "cpu"]} = Home.shift("cpu", :across)
    assert %{main: ["clock", "apps"]} = Home.shift("apps", :down)

    assert Home.reset() == @default
    assert Home.layout() == @default
  end

  test "removes and adds widgets" do
    Home.remove("clock")
    layout = Home.remove("storage")
    assert layout == %{main: ["apps"], side: ["cpu", "memory", "attention"]}
    assert Home.unused(layout) == ["clock", "storage"]

    # Such as from a page that is out of date
    assert Home.remove("clock") == layout
    assert Home.shift("clock", :up) == layout

    assert Home.add("clock").main == ["apps", "clock"]
    assert Home.add("storage").side == ["cpu", "memory", "attention", "storage"]
  end

  test "ignores what it doesn't know" do
    Homeyard.Settings.put(
      "home",
      ~s({"main": ["gone", "cpu", "cpu", 1], "side": ["cpu", "clock"]})
    )

    assert Home.layout() == %{main: ["cpu"], side: ["clock"]}

    Homeyard.Settings.put("home", "[]")
    assert Home.layout() == @default
  end

  test "tells other pages" do
    Home.subscribe()
    Task.await(Task.async(fn -> Home.remove("clock") end))
    assert_receive {:home_changed, %{main: ["apps"]}}

    Home.reset()
    refute_receive {:home_changed, _}, 50
  end
end
