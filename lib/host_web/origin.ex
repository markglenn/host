defmodule HostWeb.Origin do
  @moduledoc """
  Which pages may connect to Host. Others are refused, as a website could otherwise
  control it through the browser of the user.
  """

  @doc """
  Whether the page is of one of the hosts from the configuration, or of the address
  that was set up for HTTPS.
  """
  @spec allowed?(URI.t(), [String.t()]) :: boolean()
  def allowed?(%URI{host: host} = uri, hosts), do: host in hosts or Host.Https.origin?(uri)
end
