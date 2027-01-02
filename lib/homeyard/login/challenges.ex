defmodule Homeyard.Login.Challenges do
  @moduledoc """
  The logins with a passkey that are in progress.

  They are kept here and not in the cookie, so that each can only be used once.
  """
  use GenServer

  # Anyone who sees the login page can add them
  @max 1000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Keeps a challenge, and gives the key to get it with.
  """
  @spec put(Wax.Challenge.t()) :: String.t()
  def put(challenge), do: GenServer.call(__MODULE__, {:put, challenge})

  @spec take(term()) :: Wax.Challenge.t() | nil
  def take(key), do: GenServer.call(__MODULE__, {:take, key})

  @impl true
  def init(nil), do: {:ok, %{}}

  @impl true
  def handle_call({:put, challenge}, _from, challenges) do
    challenges = Map.filter(challenges, fn {_key, challenge} -> valid?(challenge) end)

    challenges =
      if map_size(challenges) >= @max do
        {oldest, _} = Enum.min_by(challenges, fn {_key, challenge} -> challenge.issued_at end)
        Map.delete(challenges, oldest)
      else
        challenges
      end

    key = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
    {:reply, key, Map.put(challenges, key, challenge)}
  end

  def handle_call({:take, key}, _from, challenges) do
    {challenge, challenges} = Map.pop(challenges, key)
    {:reply, if(challenge && valid?(challenge), do: challenge), challenges}
  end

  defp valid?(challenge),
    do: System.system_time(:second) - challenge.issued_at < challenge.timeout
end
