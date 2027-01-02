defmodule Homeyard.Terminals.HistoryTest do
  use ExUnit.Case, async: true

  alias Homeyard.Terminals.History

  defp add(history, parts), do: Enum.reduce(parts, history, &History.add(&2, &1))

  test "has everything until it gets too long" do
    history = add(%History{max: 10}, ["one\n", "two\n"])
    assert History.replay(history) == "one\ntwo\n"
    refute History.full_screen?(history)
  end

  test "keeps the last part, from the start of a line" do
    lines = for number <- 100..199, do: "line #{number}\n"
    replay = %History{max: 100} |> add(lines) |> History.replay()
    assert byte_size(replay) <= 200
    assert String.starts_with?(replay, "line 1")
    assert String.ends_with?(replay, "line 199\n")
  end

  test "remembers what the lost part did to the terminal" do
    start = "\e[?25l\e[?2026h\e[?1049;2004h\e[?25h\e[?25l"
    history = add(%History{max: 50}, [start | List.duplicate("\e[1;1Hsome text", 20)])
    replay = History.replay(history)

    assert String.starts_with?(replay, "\e[?1049h")
    assert replay =~ "\e[?2004h"
    assert replay =~ "\e[?25l"
    refute replay =~ "\e[?25h"
    # Nothing would be shown with this one
    refute replay =~ "2026"
    assert replay =~ ~r/[hl]\e\[1;1Hsome text/
    assert History.full_screen?(history)

    refute history |> History.add("\e[?1049l") |> History.full_screen?()
  end

  test "can be any bytes" do
    data = :binary.copy(<<0xC3, 0xFF>>, 100)
    assert %History{max: 20} |> History.add(data) |> History.replay() |> byte_size() == 20
  end
end
