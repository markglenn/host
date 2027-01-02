defmodule Homeyard.Containers do
  @moduledoc """
  The Containers context.
  """

  import Ecto.Query, warn: false

  alias Homeyard.Containers.Container
  alias Homeyard.Containers.Stats
  alias Homeyard.Docker.Client

  @doc """
  Returns the list of containers.

  ## Examples

      iex> list_containers()
      [%Container{}, ...]

  """
  @spec list_containers() :: [Container.t()]
  def list_containers do
    {:ok, containers} = Client.list_containers(all: true)
    Enum.map(containers, &Container.new/1)
  end

  @doc """
  Returns the list of containers, or an error when Docker can't be reached.
  """
  @spec fetch_containers() :: {:ok, [Container.t()]} | {:error, any()}
  def fetch_containers do
    case Client.list_containers(all: true) do
      {:ok, containers} when is_list(containers) ->
        {:ok, Enum.map(containers, &Container.new/1)}

      {:ok, response} ->
        {:error, response}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Returns the CPU and memory usage of the running containers, by container id.

  Docker measures the CPU over a second, so this takes at least that long.
  """
  @spec list_stats([Container.t()]) :: %{Container.id() => Stats.t()}
  def list_stats(containers) do
    containers
    |> Enum.filter(&(&1.status == "running"))
    |> Task.async_stream(&{&1.id, Client.get_stats(&1.id)},
      max_concurrency: 20,
      timeout: 10_000,
      on_timeout: :kill_task
    )
    |> Enum.reduce(%{}, fn
      {:ok, {id, {:ok, body}}}, stats -> Map.put(stats, id, Stats.new(body))
      _, stats -> stats
    end)
  end

  @spec get_container!(Container.id()) :: Container.t()
  def get_container!(id) do
    {:ok, container} = Client.get_container(id)
    Container.new(container)
  end
end
