defmodule Host.Settings do
  @moduledoc """
  What the user has chosen, by name.
  """
  use Ecto.Schema

  alias Host.Repo

  @primary_key {:key, :string, autogenerate: false}
  schema "settings" do
    field :value, :string
  end

  @spec get(String.t()) :: String.t() | nil
  def get(key) do
    with %__MODULE__{value: value} <- Repo.get(__MODULE__, key), do: value
  end

  @spec put(String.t(), String.t()) :: :ok
  def put(key, value) do
    Repo.insert!(%__MODULE__{key: key, value: value},
      on_conflict: {:replace, [:value]},
      conflict_target: :key
    )

    :ok
  end
end
