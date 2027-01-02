defmodule Homeyard.Apps.ImageVersion do
  @moduledoc """
  Finds newer versions of an image among its tags, such as `v1.3.0` for `v1.2.3`.

  Only tags that are written in the same way are compared. So `18.7-alpine` is never
  replaced by `18.8`, and a test version such as `2.0.0-rc1` is never offered.
  """

  # These can't read the data of an older major version by themselves
  @keep_major ~w(postgres postgresql postgis pgvector timescaledb timescaledb-ha mariadb mysql
                 percona mongo mongodb elasticsearch opensearch meilisearch clickhouse-server)

  # The last number is of packagers, who can make several of a version
  @pattern ~r/\A(v?)(\d+(?:\.\d+)+)(?:(-ls|-r)(\d+))?(-[a-z][\w.-]*)?\z/

  @doc """
  Whether a tag is of one exact version, and not one that moves, such as `18`.
  """
  @spec version?(String.t()) :: boolean()
  def version?(tag), do: read(tag) != nil

  @doc """
  The newest of the tags, when that is newer than the given one.
  """
  @spec newest(repo :: String.t(), String.t(), [String.t()]) :: String.t() | nil
  def newest(repo, tag, tags) do
    with {style, [major | _] = numbers} <- read(tag) do
      keep_major? = repo |> Path.basename() |> then(&(&1 in @keep_major))

      newer =
        for other <- tags,
            {^style, [other_major | _] = other_numbers} <- [read(other)],
            other_numbers > numbers,
            not keep_major? or other_major == major,
            # A date among versions, such as 2024.1 next to 1.8
            other_major < 1000 or major >= 1000,
            do: {other_numbers, other}

      case newer do
        [] -> nil
        newer -> newer |> Enum.max() |> elem(1)
      end
    end
  end

  @doc """
  Whether the first number of two versions differs, which often needs more care.
  """
  @spec major?(String.t(), String.t()) :: boolean()
  def major?(tag, other) do
    case {read(tag), read(other)} do
      {{_, [major | _]}, {_, [other_major | _]}} -> major != other_major
      _ -> false
    end
  end

  # How it is written, and its numbers to compare
  defp read(tag) do
    case Regex.run(@pattern, tag) do
      [_, v, numbers | rest] ->
        [package, revision, variant] = Enum.take(rest ++ ["", "", ""], 3)
        numbers = numbers |> String.split(".") |> Enum.map(&String.to_integer/1)
        revisions = if revision == "", do: [], else: [String.to_integer(revision)]
        {{v, length(numbers), package, variant}, numbers ++ revisions}

      nil ->
        nil
    end
  end
end
