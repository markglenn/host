defmodule HomeyardWeb.Origin do
  @moduledoc """
  Which pages may connect to Homeyard. Others are refused, as a website could otherwise
  control it through the browser of the user.
  """

  @doc """
  Whether the page is of one of the hosts from the configuration, or of the address
  that was set up for HTTPS.
  """
  @spec allowed?(URI.t(), [String.t()]) :: boolean()
  def allowed?(%URI{host: host} = uri, hosts), do: host in hosts or Homeyard.Https.origin?(uri)

  @doc """
  The origin for passkeys, when the page with this address can have them.

  Browsers only allow them with HTTPS or on `localhost`. Apps can have the same host as
  Homeyard, so the port has to be right too: one could otherwise ask for a passkey of Homeyard,
  and use it here.
  """
  @spec for_passkeys(URI.t()) :: String.t() | nil
  def for_passkeys(%URI{scheme: scheme, host: host, port: port} = uri) do
    own? =
      case scheme do
        "https" -> port == 443 and allowed?(uri, hosts())
        "http" -> host == "localhost" and port == HomeyardWeb.Endpoint.config(:http)[:port]
        _ -> false
      end

    if own?, do: URI.to_string(%URI{scheme: scheme, host: host, port: port})
  end

  # From the configuration. An address can't have passkeys
  defp hosts do
    case HomeyardWeb.Endpoint.config(:check_origin) do
      {__MODULE__, :allowed?, [hosts]} -> Enum.reject(hosts, &address?/1)
      _ -> []
    end
  end

  defp address?(host), do: match?({:ok, _ip}, :inet.parse_address(to_charlist(host)))
end
