defmodule Homeyard.Docker.LogStream do
  @moduledoc """
  Decodes the stream format Docker uses for containers without a TTY.

  Docker puts an 8 byte header before each piece of output: one byte for the
  stream (stdin, stdout or stderr), three empty bytes, and the payload size.
  """

  @doc """
  Removes the headers from a stream of chunks, leaving only the output.

  Frames may be split across chunks, or several may arrive in one chunk.
  """
  @spec demultiplex(Enumerable.t()) :: Enumerable.t()
  def demultiplex(chunks) do
    Stream.transform(chunks, <<>>, fn chunk, buffer -> take_frames(buffer <> chunk, []) end)
  end

  defp take_frames(<<_type, 0, 0, 0, size::32, payload::binary-size(size), rest::binary>>, acc),
    do: take_frames(rest, [payload | acc])

  defp take_frames(incomplete, acc), do: {Enum.reverse(acc), incomplete}
end
