defmodule Homeyard.Containers.PortBinding do
  defstruct [:host_ip, :host_port, :protocol, :container_port]

  @type t :: %__MODULE__{
          host_ip: String.t(),
          host_port: String.t(),
          container_port: String.t(),
          protocol: :udp | :tcp
        }

  @doc """
  Who can reach the port: every device, only this machine, or those that can reach one
  address of it. Containers on the network of the machine have no address here.
  """
  @spec reach(t()) :: :everyone | :this_machine | {:address, String.t()}
  def reach(%__MODULE__{host_ip: ip}) when ip in [nil, "", "0.0.0.0", "::"], do: :everyone
  def reach(%__MODULE__{host_ip: "127." <> _}), do: :this_machine
  def reach(%__MODULE__{host_ip: "::1"}), do: :this_machine
  def reach(%__MODULE__{host_ip: ip}), do: {:address, ip}

  @spec new({binary(), [map(), ...]} | map()) :: t()
  def new({container_port, [%{"HostIp" => host_ip, "HostPort" => host_port}]})
      when is_binary(container_port) do
    [container_port, protocol] = String.split(container_port, "/")

    %__MODULE__{
      host_ip: host_ip,
      host_port: host_port,
      container_port: container_port,
      protocol: String.to_existing_atom(protocol)
    }
  end

  def new(%{
        "IP" => host_ip,
        "PrivatePort" => container_port,
        "PublicPort" => host_port,
        "Type" => protocol
      }) do
    %__MODULE__{
      host_ip: host_ip,
      host_port: host_port,
      container_port: container_port,
      protocol: String.to_existing_atom(protocol)
    }
  end

  def new(%{"PrivatePort" => container_port, "Type" => protocol}) do
    %__MODULE__{
      container_port: container_port,
      protocol: String.to_existing_atom(protocol)
    }
  end
end
