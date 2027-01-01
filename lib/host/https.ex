defmodule Host.Https do
  @moduledoc """
  Opens Host on a name of the user's own domain, with HTTPS.

  This is next to the address that it always has, so a mistake here locks nobody
  out. `Host.Https.Server` does the work, and this has what the user chose.
  """

  alias Host.Https.Certificate
  alias Host.Https.Provider
  alias Host.Https.Server
  alias Host.Settings
  alias Phoenix.PubSub

  @setting "https"
  @topic "https"

  defstruct [:name, :provider, port: 443, variables: %{}, ip: nil]

  @type t :: %__MODULE__{
          name: String.t(),
          provider: String.t(),
          port: pos_integer(),
          variables: %{String.t() => String.t()},
          # Where the name led to the last time, for when it can't be looked up
          ip: String.t() | nil
        }

  @type status :: %{
          # What is being done now
          step: :checking | :certificate | nil,
          # Whether Host can be opened there
          running: boolean(),
          error: String.t() | nil
        }

  @doc """
  Broadcasts `:https_changed` when the status is another one.
  """
  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: PubSub.subscribe(Host.PubSub, @topic)

  @doc false
  def broadcast, do: PubSub.broadcast(Host.PubSub, @topic, :https_changed)

  @spec get() :: t() | nil
  def get do
    with json when json not in [nil, ""] <- Settings.get(@setting),
         {:ok, %{"name" => name, "provider" => provider, "port" => port} = saved} <-
           Jason.decode(json) do
      %__MODULE__{
        name: name,
        provider: provider,
        port: port,
        variables: saved["variables"] || %{},
        ip: saved["ip"]
      }
    else
      _ -> nil
    end
  end

  @doc false
  def put(nil), do: Settings.put(@setting, "", log: false)

  def put(%__MODULE__{} = https),
    do: Settings.put(@setting, https |> Map.from_struct() |> Jason.encode!(), log: false)

  @doc """
  Checks what the user filled in, and starts getting a certificate for it.

  Keys that are empty keep what they were, for the same provider.
  """
  @spec turn_on(map()) :: :ok | {:error, String.t()}
  def turn_on(params) do
    with {:ok, name} <- check_name(params["name"]),
         {:ok, port} <- check_port(params["port"]),
         {:ok, provider, variables} <- check_provider(params) do
      call(
        {:turn_on, %__MODULE__{name: name, port: port, provider: provider, variables: variables}}
      )
    end
  end

  @spec turn_off() :: :ok | {:error, String.t()}
  def turn_off, do: call(:turn_off)

  @doc """
  Tries again what failed.
  """
  @spec retry() :: :ok | {:error, String.t()}
  def retry, do: call(:retry)

  @spec status() :: status()
  def status do
    case call(:status) do
      {:error, error} -> %{step: nil, running: false, error: error}
      status -> status
    end
  end

  # It isn't there yet when Host was updated without a restart
  defp call(message) do
    GenServer.call(Server, message, 20_000)
  catch
    :exit, _reason -> {:error, "Restart Host first"}
  end

  @doc """
  The address in the browser.
  """
  @spec url(t()) :: String.t()
  def url(%{name: name, port: 443}), do: "https://#{name}"
  def url(%{name: name, port: port}), do: "https://#{name}:#{port}"

  @doc """
  When the certificate has to be renewed by.
  """
  @spec valid_until(t()) :: DateTime.t() | nil
  def valid_until(%{name: name}) do
    with %{until: until} <- Certificate.expires(name), do: until
  end

  @doc """
  Whether a page of this address may connect to Host.

  Apps have the same name and another port, so the port has to be right too.
  """
  @spec origin?(URI.t()) :: boolean()
  def origin?(%URI{scheme: "https", host: host, port: port}),
    do: match?(%{name: ^host, port: ^port}, get())

  def origin?(_uri), do: false

  defp check_name(name) do
    name =
      (name || "") |> String.trim() |> String.downcase() |> String.replace_prefix("https://", "")

    name = String.trim_trailing(name, "/")
    label = "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?"
    labels = String.split(name, ".")

    cond do
      byte_size(name) > 253 or not (name =~ ~r/\A#{label}(\.#{label})+\z/) ->
        {:error, "Fill in a whole name, such as host.example.com"}

      List.last(labels) in ~w(local lan home internal localdomain localhost corp test arpa) ->
        {:error,
         "There are no public certificates for .#{List.last(labels)}. It has to be a domain that you own"}

      List.last(labels) =~ ~r/\A\d+\z/ ->
        {:error, "Fill in a name, not an IP address"}

      true ->
        {:ok, name}
    end
  end

  defp check_port(port) do
    case Integer.parse(String.trim(port || "")) do
      {port, ""} when port in 1..65_535 -> {:ok, port}
      _ -> {:error, "Fill in a port from 1 to 65535"}
    end
  end

  defp check_provider(%{"provider" => "other"} = params) do
    code = String.trim(params["code"] || "")

    with {:code, true} <- {:code, code =~ ~r/\A[a-z0-9]{1,40}\z/ and code not in ~w(manual exec)},
         {:ok, new} <- Provider.parse_variables(params["variables"]["other"] || ""),
         variables = if(new == %{}, do: saved(code), else: new),
         true <- variables != %{} do
      {:ok, code, variables}
    else
      {:code, false} -> {:error, "Fill in the code of the provider, as in the list of lego"}
      false -> {:error, "Fill in the variables of the provider"}
      error -> error
    end
  end

  defp check_provider(%{"provider" => id} = params) do
    case Provider.get(id) do
      nil ->
        {:error, "Choose where the DNS of your domain is managed"}

      %{fields: fields} ->
        saved = saved(id)

        variables =
          Map.new(fields, fn {name, _label} ->
            value = String.trim(params["variables"][name] || "")
            {name, if(value == "", do: saved[name] || "", else: value)}
          end)

        case Enum.find(fields, fn {name, _label} -> variables[name] == "" end) do
          nil -> check_values(id, variables)
          {_name, label} -> {:error, "Fill in the #{label}"}
        end
    end
  end

  defp check_provider(_params), do: {:error, "Choose where the DNS of your domain is managed"}

  defp check_values(id, variables) do
    if Enum.any?(variables, fn {_name, value} -> value =~ ~r/[[:cntrl:]]/ end),
      do: {:error, "A key can't have more than one line"},
      else: {:ok, id, variables}
  end

  defp saved(provider) do
    case get() do
      %{provider: ^provider, variables: variables} -> variables
      _ -> %{}
    end
  end
end
