defmodule Homeyard.Widgets.Instance do
  @moduledoc """
  A widget that the user has set up. There can be several of a kind.
  """

  # The settings have passwords, which must not end up in a log
  @derive {Inspect, except: [:settings]}
  @enforce_keys [:id, :kind, :title, :settings, :origin]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          id: String.t(),
          kind: String.t(),
          title: String.t(),
          settings: %{String.t() => String.t()},
          origin: String.t()
        }
end
