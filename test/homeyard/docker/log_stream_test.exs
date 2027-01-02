defmodule Homeyard.Docker.LogStreamTest do
  use ExUnit.Case, async: true

  alias Homeyard.Docker.LogStream

  defp frame(type, payload), do: <<type, 0, 0, 0, byte_size(payload)::32, payload::binary>>

  defp demultiplex(chunks), do: chunks |> LogStream.demultiplex() |> Enum.to_list()

  test "removes the header, including for lines longer than 127 bytes" do
    line = String.duplicate("x", 300) <> "\n"

    assert demultiplex([frame(1, line)]) == [line]
  end

  test "splits several frames that arrive in one chunk" do
    assert demultiplex([frame(1, "out\n") <> frame(2, "err\n")]) == ["out\n", "err\n"]
  end

  test "joins frames that are split at any point" do
    data = frame(1, "héllo\n") <> frame(2, "err\n")

    for at <- 1..(byte_size(data) - 1) do
      <<first::binary-size(^at), second::binary>> = data
      assert demultiplex([first, second]) == ["héllo\n", "err\n"]
    end
  end
end
