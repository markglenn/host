defmodule Homeyard.Login.Attempts do
  @moduledoc """
  Limits how often each visitor can try a password.
  """
  use GenServer

  @limit 10
  @minutes 15

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Counts an attempt, unless there were too many.
  """
  @spec add(term()) :: :ok | {:error, String.t()}
  def add(visitor), do: GenServer.call(__MODULE__, {:add, visitor})

  @spec clear(term()) :: :ok
  def clear(visitor), do: GenServer.call(__MODULE__, {:clear, visitor})

  @impl true
  def init(nil), do: {:ok, %{}}

  @impl true
  def handle_call({:add, visitor}, _from, visitors) do
    now = System.monotonic_time(:second)
    visitors = Map.reject(visitors, fn {_visitor, {_count, ends}} -> ends <= now end)

    case Map.get(visitors, visitor, {0, now + @minutes * 60}) do
      {@limit, ends} ->
        minutes = ceil((ends - now) / 60)
        unit = if minutes == 1, do: "minute", else: "minutes"
        {:reply, {:error, "Too many wrong passwords. Try again in #{minutes} #{unit}"}, visitors}

      {count, ends} ->
        {:reply, :ok, Map.put(visitors, visitor, {count + 1, ends})}
    end
  end

  def handle_call({:clear, visitor}, _from, visitors),
    do: {:reply, :ok, Map.delete(visitors, visitor)}
end
