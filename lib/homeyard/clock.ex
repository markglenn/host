defmodule Homeyard.Clock do
  @moduledoc """
  How the clock on the home screen shows the time.
  """

  alias Homeyard.Settings

  @setting "clock"
  @formats ["auto", "12", "24"]

  @doc """
  Hours up to `"12"` or `"24"`, or `"auto"` for what the browser would use.
  """
  @spec format() :: String.t()
  def format, do: Settings.get(@setting) || "auto"

  @spec put_format(String.t()) :: :ok | {:error, :not_found}
  def put_format(format) when format in @formats, do: Settings.put(@setting, format)
  def put_format(_format), do: {:error, :not_found}
end
