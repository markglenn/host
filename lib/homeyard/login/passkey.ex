defmodule Homeyard.Login.Passkey do
  @moduledoc """
  Passkeys, which open Homeyard in place of the password.

  Homeyard has no users, so each one is another key to the same door. A browser only uses a
  passkey on the host that it was made for, and only with HTTPS or on `localhost`.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Homeyard.Login.Challenges
  alias Homeyard.Repo
  alias Homeyard.Settings

  @user_setting "passkey_user"
  # EdDSA, ES256 and RS256, which together cover every device
  @algorithms [-8, -7, -257]
  @seconds 300
  @max_name 60

  # The id is the one that the device gave it, as text
  @primary_key {:id, :string, autogenerate: false}
  schema "passkeys" do
    field :name, :string
    field :host, :string
    field :public_key, :binary, redact: true
    field :added_at, :utc_datetime
    field :used_at, :utc_datetime
  end

  @type t :: %__MODULE__{}

  @spec list() :: [t()]
  def list, do: Repo.all(order_by(__MODULE__, [passkey], [passkey.added_at, passkey.name]))

  @doc """
  Whether there are passkeys for this origin, such as `https://homeyard.example.com`.
  """
  @spec any?(String.t()) :: boolean()
  def any?(origin), do: Repo.exists?(where(__MODULE__, host: ^host(origin)))

  @spec check_name(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def check_name(name) do
    name = String.trim(name)

    cond do
      name == "" -> {:error, "Fill in a name"}
      String.length(name) > @max_name -> {:error, "Use a name of at most #{@max_name} characters"}
      true -> {:ok, name}
    end
  end

  @doc """
  Starts making a passkey. The options are for the browser, and the challenge is for
  `add/3`.
  """
  @spec new(String.t()) :: {Wax.Challenge.t(), map()}
  def new(origin) do
    challenge = Wax.new_registration_challenge(challenge_options(origin))

    options = %{
      challenge: encode(challenge.bytes),
      rp: %{id: challenge.rp_id, name: "Homeyard"},
      # A device keeps one passkey for each user, so everyone is the same one
      user: %{id: user(), name: "Homeyard", displayName: "Homeyard"},
      pubKeyCredParams: for(alg <- @algorithms, do: %{type: "public-key", alg: alg}),
      excludeCredentials:
        for(
          id <- Repo.all(from p in __MODULE__, where: p.host == ^challenge.rp_id, select: p.id),
          do: %{type: "public-key", id: id}
        ),
      authenticatorSelection: %{
        residentKey: "required",
        requireResidentKey: true,
        userVerification: "required"
      },
      attestation: "none",
      timeout: @seconds * 1000
    }

    {challenge, options}
  end

  @doc """
  Saves the passkey that the browser made.
  """
  @spec add(String.t(), map(), Wax.Challenge.t()) :: :ok | {:error, String.t()}
  def add(name, response, challenge) do
    with {:ok, [attestation, client_data]} <-
           decode(response, ["attestationObject", "clientDataJSON"]),
         {:ok, {%{attested_credential_data: %{} = data}, _attestation}} <-
           Wax.register(attestation, client_data, challenge) do
      row = %{
        id: encode(data.credential_id),
        name: name,
        host: challenge.rp_id,
        public_key: :erlang.term_to_binary(data.credential_public_key),
        added_at: DateTime.utc_now(:second)
      }

      case Repo.insert_all(__MODULE__, [row], on_conflict: :nothing) do
        {1, _} -> :ok
        {0, _} -> {:error, "Homeyard already has this passkey"}
      end
    else
      {:error, %Wax.ExpiredChallengeError{}} -> {:error, "That took too long. Try again"}
      _ -> {:error, "The passkey can't be used. Try again"}
    end
  end

  @doc """
  Starts a login. The options are for the browser, and the key is for `verify/2`.
  """
  @spec request(String.t()) :: {String.t(), map()}
  def request(origin) do
    challenge = Wax.new_authentication_challenge(challenge_options(origin))

    options = %{
      challenge: encode(challenge.bytes),
      rpId: challenge.rp_id,
      userVerification: "required",
      timeout: @seconds * 1000
    }

    {Challenges.put(challenge), options}
  end

  @doc """
  Gives the id of the passkey that the browser used. Works once for each request.
  """
  @spec verify(map(), term()) :: {:ok, String.t()} | {:error, String.t()}
  def verify(response, key) do
    with {:challenge, %{} = challenge} <- {:challenge, Challenges.take(key)},
         {:ok, [credential_id, data, signature, client_data]} <-
           decode(response, ["id", "authenticatorData", "signature", "clientDataJSON"]),
         id = encode(credential_id),
         {:passkey, %{} = passkey} <-
           {:passkey, Repo.get_by(__MODULE__, id: id, host: challenge.rp_id)},
         keys = [{credential_id, :erlang.binary_to_term(passkey.public_key, [:safe])}],
         {:ok, _data} <-
           Wax.authenticate(credential_id, data, signature, client_data, challenge, keys) do
      Repo.update_all(where(__MODULE__, id: ^id), set: [used_at: DateTime.utc_now(:second)])
      {:ok, id}
    else
      {:challenge, nil} -> {:error, "That took too long. Try again"}
      {:passkey, nil} -> {:error, "Homeyard doesn't have that passkey. It may have been removed"}
      _ -> {:error, "That passkey didn't work. Try again, or use the password"}
    end
  end

  # Without a screen lock, a passkey would be less than the password. Who made the device
  # doesn't matter, so that isn't checked.
  defp challenge_options(origin) do
    [
      origin: origin,
      rp_id: host(origin),
      user_verification: "required",
      allowed_cose_algs: @algorithms,
      verify_trust_root: false,
      timeout: @seconds
    ]
  end

  defp host(origin), do: URI.parse(origin).host

  defp user do
    with nil <- Settings.get(@user_setting) do
      user = encode(:crypto.strong_rand_bytes(32))
      Settings.put(@user_setting, user)
      user
    end
  end

  defp decode(response, names) when is_map(response) do
    Enum.reduce_while(Enum.reverse(names), {:ok, []}, fn name, {:ok, values} ->
      with text when is_binary(text) <- response[name],
           {:ok, value} <- Base.url_decode64(text, padding: false) do
        {:cont, {:ok, [value | values]}}
      else
        _ -> {:halt, :error}
      end
    end)
  end

  defp decode(_response, _names), do: :error

  defp encode(bytes), do: Base.url_encode64(bytes, padding: false)
end
