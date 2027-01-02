defmodule Homeyard.PasskeyDevice do
  @moduledoc """
  A device that makes and uses passkeys, in place of a browser.
  """

  @doc """
  Makes a passkey for the options of the server. Gives it with what the browser answers.
  """
  def create(options, origin, opts \\ []) do
    {<<4, x::binary-32, y::binary-32>>, private} = :crypto.generate_key(:ecdh, :secp256r1)
    id = :crypto.strong_rand_bytes(16)
    bytes = fn value -> %CBOR.Tag{tag: :bytes, value: value} end
    key = CBOR.encode(%{1 => 2, 3 => -7, -1 => 1, -2 => bytes.(x), -3 => bytes.(y)})

    # With the key, after the flags
    data =
      data(options.rp.id, 0x40, opts) <> <<0::128, byte_size(id)::16>> <> id <> key

    attestation =
      CBOR.encode(%{"fmt" => "none", "attStmt" => %{}, "authData" => bytes.(data)})

    response = %{
      "attestationObject" => encode(attestation),
      "clientDataJSON" => encode(client_data("webauthn.create", options.challenge, origin))
    }

    {%{id: id, private: private}, response}
  end

  @doc """
  What the browser answers when a passkey is used.
  """
  def use(passkey, options, origin, opts \\ []) do
    data = data(options["rpId"], 0, opts)
    client_data = client_data("webauthn.get", options["challenge"], origin)
    signed = data <> :crypto.hash(:sha256, client_data)

    %{
      "id" => encode(passkey.id),
      "authenticatorData" => encode(data),
      "signature" => encode(:crypto.sign(:ecdsa, :sha256, signed, [passkey.private, :secp256r1])),
      "clientDataJSON" => encode(client_data)
    }
  end

  # The flags say that someone was there, and that they unlocked the device
  defp data(host, flags, opts) do
    flags = flags + if(opts[:unlocked] == false, do: 0x01, else: 0x05)
    :crypto.hash(:sha256, host) <> <<flags, 0::32>>
  end

  defp client_data(type, challenge, origin),
    do: Jason.encode!(%{type: type, challenge: challenge, origin: origin, crossOrigin: false})

  defp encode(bytes), do: Base.url_encode64(bytes, padding: false)
end
