defmodule NeuZeitWeb.VirtualAuthenticator do
  @moduledoc """
  A software passkey for tests.

  It answers the server's WebAuthn options with the JSON that
  `@simplewebauthn/browser` sends: an ES256 key pair, "none" attestation and
  the user present and user verified flags set.
  """

  import Bitwise

  defstruct [:credential_id, :private_key, :public_key, :user_handle, :origin]

  @user_present 0x01
  @user_verified 0x04
  @attested_data 0x40

  def new(opts \\ []) do
    {public_key, private_key} = :crypto.generate_key(:ecdh, :prime256v1)

    %__MODULE__{
      credential_id: :crypto.strong_rand_bytes(16),
      private_key: private_key,
      public_key: public_key,
      origin: Keyword.get(opts, :origin, NeuZeitWeb.Endpoint.url())
    }
  end

  @doc "Creates the passkey. Returns the registration response and the authenticator."
  def register(authenticator, %{"challenge" => challenge, "rp" => %{"id" => rp_id}} = options) do
    <<4, x::binary-size(32), y::binary-size(32)>> = authenticator.public_key
    cose_key = CBOR.encode(%{1 => 2, 3 => -7, -1 => 1, -2 => bytes(x), -3 => bytes(y)})
    id = authenticator.credential_id

    auth_data =
      :crypto.hash(:sha256, rp_id) <>
        <<@user_present ||| @user_verified ||| @attested_data, 0::32>> <>
        <<0::128, byte_size(id)::16>> <> id <> cose_key

    attestation =
      CBOR.encode(%{"fmt" => "none", "attStmt" => %{}, "authData" => bytes(auth_data)})

    response = %{
      "id" => encode(id),
      "rawId" => encode(id),
      "type" => "public-key",
      "response" => %{
        "clientDataJSON" => encode(client_data(authenticator, "webauthn.create", challenge)),
        "attestationObject" => encode(attestation),
        "transports" => ["internal"]
      },
      "clientExtensionResults" => %{}
    }

    {response, %{authenticator | user_handle: options["user"]["id"]}}
  end

  @doc "Signs in with the passkey. `:sign_count` sets the counter the device reports."
  def sign_in(authenticator, %{"challenge" => challenge, "rpId" => rp_id}, opts \\ []) do
    sign_count = Keyword.get(opts, :sign_count, 0)
    client_data = client_data(authenticator, "webauthn.get", challenge)

    auth_data =
      :crypto.hash(:sha256, rp_id) <> <<@user_present ||| @user_verified, sign_count::32>>

    signature =
      :crypto.sign(
        :ecdsa,
        :sha256,
        auth_data <> :crypto.hash(:sha256, client_data),
        [authenticator.private_key, :prime256v1]
      )

    id = encode(authenticator.credential_id)

    %{
      "id" => id,
      "rawId" => id,
      "type" => "public-key",
      "response" => %{
        "clientDataJSON" => encode(client_data),
        "authenticatorData" => encode(auth_data),
        "signature" => encode(signature),
        "userHandle" => authenticator.user_handle
      },
      "clientExtensionResults" => %{}
    }
  end

  defp client_data(authenticator, type, challenge) do
    Jason.encode!(%{
      type: type,
      challenge: challenge,
      origin: authenticator.origin,
      crossOrigin: false
    })
  end

  defp bytes(value), do: %CBOR.Tag{tag: :bytes, value: value}

  defp encode(value), do: Base.url_encode64(value, padding: false)
end
