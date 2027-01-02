defmodule Homeyard.Settings do
  @moduledoc """
  What the user has chosen, by name.
  """
  use Ecto.Schema

  alias Homeyard.Repo

  @primary_key {:key, :string, autogenerate: false}
  schema "settings" do
    field :value, :string
  end

  @spec get(String.t()) :: String.t() | nil
  def get(key) do
    with %__MODULE__{value: value} <- Repo.get(__MODULE__, key), do: value
  end

  @doc """
  Saves a setting. With `log: false` the value stays out of the log.
  """
  @spec put(String.t(), String.t(), keyword()) :: :ok
  def put(key, value, opts \\ []) do
    Repo.insert!(
      %__MODULE__{key: key, value: value},
      [on_conflict: {:replace, [:value]}, conflict_target: :key] ++ Keyword.take(opts, [:log])
    )

    :ok
  end
end
