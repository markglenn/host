defmodule Homeyard.Https.Network do
  @moduledoc """
  The addresses of this machine, and whether the name of Homeyard leads to one of them.

  A certificate doesn't need that, so what is wrong with it is only shown.
  """

  import Bitwise

  @public_dns [{{1, 1, 1, 1}, 53}, {{8, 8, 8, 8}, 53}]

  @type ip :: :inet.ip4_address()

  @doc """
  The addresses of this machine that can be used, the best one first.
  """
  @spec addresses() :: [ip()]
  def addresses do
    main = main_address()

    for({name, options} <- interfaces(), not docker?(name), {:addr, ip} <- options, do: ip)
    |> Enum.filter(&(private?(&1) and not loopback?(&1)))
    |> Enum.uniq()
    |> Enum.sort_by(&{&1 != main, tailscale?(&1), &1})
  end

  @doc """
  The address of this machine in Tailscale.
  """
  @spec tailscale() :: ip() | nil
  def tailscale do
    Enum.find_value(interfaces(), fn {name, options} ->
      if to_string(name) =~ ~r/\Atailscale/,
        do: Enum.find_value(options, &match_tailscale/1)
    end)
  end

  defp match_tailscale({:addr, {_, _, _, _} = ip}), do: if(tailscale?(ip), do: ip)
  defp match_tailscale(_option), do: nil

  @doc """
  Why a name can't be used to open Homeyard at home, or `nil` when it can.

  One that leads to the internet is left to the user, as Caddy refuses visitors from
  there.
  """
  @spec problem(String.t()) :: String.t() | nil
  def problem(name) do
    case lookup(name) do
      [] ->
        not_found(name, public_lookup(name))

      ips ->
        if Enum.all?(ips, &(private?(&1) and not mine?(&1))),
          do: "#{name} leads to #{format(hd(ips))}, which isn't this machine"
    end
  end

  defp not_found(name, []),
    do: "There is no DNS record for #{name} yet. A new one can take a few minutes"

  # Many routers leave these out, to protect devices at home against websites
  defp not_found(name, [ip | _]) do
    if private?(ip),
      do:
        "#{name} exists, but your router or DNS server hides it, as it leads to an address at " <>
          "home. Look for \"DNS rebind protection\" in its settings, and add an exception for #{name}",
      else: "This machine can't look up #{name}, but others can. Try again in a few minutes"
  end

  defp mine?(ip),
    do:
      loopback?(ip) or Enum.any?(interfaces(), fn {_name, options} -> {:addr, ip} in options end)

  # Private networks, and the shared addresses that Tailscale uses
  @spec private?(ip()) :: boolean()
  def private?({10, _, _, _}), do: true
  def private?({172, b, _, _}) when b in 16..31, do: true
  def private?({192, 168, _, _}), do: true
  def private?({127, _, _, _}), do: true
  def private?({100, b, _, _}) when band(b, 0b11000000) == 64, do: true
  def private?(_ip), do: false

  @spec tailscale?(ip()) :: boolean()
  def tailscale?({100, _, _, _}), do: true
  def tailscale?(_ip), do: false

  defp loopback?({127, _, _, _}), do: true
  defp loopback?(_ip), do: false

  @spec format(ip()) :: String.t()
  def format(ip), do: ip |> :inet.ntoa() |> to_string()

  defp interfaces do
    case :inet.getifaddrs() do
      {:ok, interfaces} -> interfaces
      {:error, _reason} -> []
    end
  end

  defp docker?(name), do: to_string(name) =~ ~r/\A(docker|br-|veth|virbr)/

  # The one that is used for other networks. This sends nothing.
  defp main_address do
    with {:ok, socket} <- :gen_udp.open(0, [:inet]) do
      try do
        with :ok <- :gen_udp.connect(socket, {1, 1, 1, 1}, 53),
             {:ok, {ip, _port}} <- :inet.sockname(socket),
             do: ip
      after
        :gen_udp.close(socket)
      end
    end
  end

  @doc """
  The addresses of a name, as other programs on this machine would find them.
  """
  @spec lookup(String.t()) :: [ip()]
  def lookup(name) do
    case Application.get_env(:homeyard, Homeyard.Https, [])[:lookup] do
      nil ->
        case :inet.getaddrs(to_charlist(name), :inet) do
          {:ok, ips} -> ips
          {:error, _reason} -> []
        end

      # Tests have names that don't exist
      lookup ->
        lookup.(name)
    end
  end

  defp public_lookup(name) do
    :inet_res.lookup(to_charlist(name), :in, :a, [nameservers: @public_dns], 3_000)
  end
end
