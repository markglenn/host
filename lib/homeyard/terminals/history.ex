defmodule Homeyard.Terminals.History do
  @moduledoc """
  The last part of a shell's output, to show it again in another browser.

  The start of it gets lost at some point. What that did to the terminal, such as
  opening the screen of an editor, is remembered.
  """

  defstruct chunks: [], size: 0, cut: false, modes: %{}, max: 262_144

  @type t :: %__MODULE__{}

  # Switches of a terminal, such as 1049 for the other screen, and 25 for the cursor
  @mode ~r/\e\[\?([\d;]+)([hl])/

  # While this is on, nothing is shown
  @sync "2026"

  @other_screens ["1049", "1047", "47"]

  @spec add(t(), binary()) :: t()
  def add(history, data) do
    history = %{
      history
      | chunks: [history.chunks | data],
        size: history.size + byte_size(data)
    }

    # Not each time, as that would copy all of it
    if history.size > 2 * history.max, do: cut(history), else: history
  end

  defp cut(%{max: max} = history) do
    all = IO.iodata_to_binary(history.chunks)
    start = byte_size(all) - max
    start = start + clean_start(binary_part(all, start, max))
    <<old::binary-size(^start), rest::binary>> = all

    # Without the copy, all of it would be kept in memory
    %{
      history
      | chunks: [:binary.copy(rest)],
        size: byte_size(rest),
        cut: true,
        modes: modes(history.modes, old)
    }
  end

  # Not halfway a line, or a sequence that would then be shown as text
  defp clean_start(data) do
    case :binary.match(data, ["\n", "\e["]) do
      {at, 1} -> at + 1
      {at, 2} -> at
      :nomatch -> 0
    end
  end

  defp modes(modes, data) do
    for [_, numbers, switch] <- Regex.scan(@mode, data),
        number <- String.split(numbers, ";", trim: true),
        number != @sync,
        into: modes,
        do: {number, switch}
  end

  @doc """
  What brings a new terminal to where it is now.
  """
  @spec replay(t()) :: binary()
  def replay(%{cut: false} = history), do: IO.iodata_to_binary(history.chunks)

  def replay(history) do
    # The other screen comes first, as the rest is about what is on it
    modes =
      history.modes
      |> Enum.sort_by(fn {number, _switch} -> number not in @other_screens end)
      |> Enum.map(fn {number, switch} -> "\e[?#{number}#{switch}" end)

    IO.iodata_to_binary([modes | history.chunks])
  end

  @doc """
  Whether a full screen program is shown, such as an editor.
  """
  @spec full_screen?(t()) :: boolean()
  def full_screen?(history) do
    modes = modes(history.modes, IO.iodata_to_binary(history.chunks))
    Enum.any?(@other_screens, &(modes[&1] == "h"))
  end
end
