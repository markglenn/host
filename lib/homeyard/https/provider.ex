defmodule Homeyard.Https.Provider do
  @moduledoc """
  The companies that manage the DNS of a domain, as `lego` knows them.

  Those that are used the most have their fields here. Every other one can be used
  with its code and variables from https://go-acme.github.io/lego/dns.
  """

  @type field :: {variable :: String.t(), label :: String.t()}
  @type t :: %{
          id: String.t(),
          name: String.t(),
          fields: [field()],
          help: String.t() | nil,
          url: String.t() | nil
        }

  @providers [
    %{
      id: "cloudflare",
      name: "Cloudflare",
      fields: [{"CF_DNS_API_TOKEN", "API token"}],
      help:
        "Make a token with the template \"Edit zone DNS\", and only give it the zone of your domain.",
      url: "https://dash.cloudflare.com/profile/api-tokens"
    },
    %{
      id: "desec",
      name: "deSEC",
      fields: [{"DESEC_TOKEN", "Token"}],
      help: nil,
      url: "https://desec.io/tokens"
    },
    %{
      id: "digitalocean",
      name: "DigitalOcean",
      fields: [{"DO_AUTH_TOKEN", "Access token"}],
      help: nil,
      url: "https://cloud.digitalocean.com/account/api/tokens"
    },
    %{
      id: "gandiv5",
      name: "Gandi",
      fields: [{"GANDIV5_PERSONAL_ACCESS_TOKEN", "Personal access token"}],
      help: nil,
      url: nil
    },
    %{
      id: "godaddy",
      name: "GoDaddy",
      fields: [{"GODADDY_API_KEY", "API key"}, {"GODADDY_API_SECRET", "API secret"}],
      help: nil,
      url: "https://developer.godaddy.com/keys"
    },
    %{
      id: "hetzner",
      name: "Hetzner",
      fields: [{"HETZNER_API_TOKEN", "API token"}],
      help: nil,
      url: nil
    },
    %{
      id: "ionos",
      name: "IONOS",
      fields: [{"IONOS_API_KEY", "API key, as prefix.secret"}],
      help: nil,
      url: "https://developer.hosting.ionos.com/docs/getstarted"
    },
    %{
      id: "namecheap",
      name: "Namecheap",
      fields: [{"NAMECHEAP_API_USER", "API user"}, {"NAMECHEAP_API_KEY", "API key"}],
      help: nil,
      url: nil
    },
    %{
      id: "netcup",
      name: "netcup",
      fields: [
        {"NETCUP_CUSTOMER_NUMBER", "Customer number"},
        {"NETCUP_API_KEY", "API key"},
        {"NETCUP_API_PASSWORD", "API password"}
      ],
      help: nil,
      url: nil
    },
    %{
      id: "porkbun",
      name: "Porkbun",
      fields: [{"PORKBUN_API_KEY", "API key"}, {"PORKBUN_SECRET_API_KEY", "Secret API key"}],
      help: "Also turn on \"API access\" for your domain.",
      url: "https://porkbun.com/account/api"
    },
    %{
      id: "route53",
      name: "Amazon Route 53",
      fields: [
        {"AWS_ACCESS_KEY_ID", "Access key ID"},
        {"AWS_SECRET_ACCESS_KEY", "Secret access key"},
        {"AWS_REGION", "Region, such as us-east-1"}
      ],
      help: nil,
      url: nil
    }
  ]

  @spec list() :: [t()]
  def list, do: @providers

  @spec get(String.t()) :: t() | nil
  def get(id), do: Enum.find(@providers, &(&1.id == id))

  @doc """
  Reads the variables of another provider, with one on each line as `NAME=value`.
  """
  @spec parse_variables(String.t()) :: {:ok, %{String.t() => String.t()}} | {:error, String.t()}
  def parse_variables(text) do
    text
    |> String.split(["\r\n", "\n"], trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.reduce_while({:ok, %{}}, fn line, {:ok, variables} ->
      with [name, value] <- String.split(line, "=", parts: 2),
           name = String.trim(name),
           # Those of lego itself could change what it does
           true <- name =~ ~r/\A[A-Z][A-Z0-9_]{0,99}\z/ and not String.starts_with?(name, "LEGO_") do
        {:cont, {:ok, Map.put(variables, name, String.trim(value))}}
      else
        _ -> {:halt, {:error, "Write each variable on its own line, as NAME=value"}}
      end
    end)
  end
end
