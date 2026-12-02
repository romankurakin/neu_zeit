defmodule NeuZeitWeb.Passkeys do
  @moduledoc """
  WebAuthn ceremonies for passkeys.

  The server gives `@simplewebauthn/browser` the options with a fresh
  challenge; the browser asks the device to create or use a passkey and sends
  back the response; Wax checks it against the challenge, the origin and the
  stored public key. Options and responses use the WebAuthn JSON form, with
  binary values in unpadded base64url.

  Passkeys must be discoverable and the device must verify the person (PIN,
  fingerprint or face), so a passkey alone is a complete sign-in.
  """
  require Logger

  alias NeuZeit.Accounts
  alias NeuZeit.Accounts.Passkey

  @timeout_seconds 300

  # ES256, EdDSA and RS256 cover current platform and security-key authenticators.
  @algorithms [-7, -8, -257]

  @doc "Starts registration for the account. Returns the challenge and the browser options."
  def registration(user) do
    challenge =
      Wax.new_registration_challenge(
        challenge_options() ++ [attestation: "none", verify_trust_root: false]
      )

    options = %{
      challenge: encode(challenge.bytes),
      rp: %{id: challenge.rp_id, name: "NeuZeit"},
      user: %{id: encode(Ecto.UUID.dump!(user.id)), name: user.name, displayName: user.name},
      pubKeyCredParams: Enum.map(@algorithms, &%{type: "public-key", alg: &1}),
      timeout: @timeout_seconds * 1000,
      attestation: "none",
      excludeCredentials:
        Enum.map(user.passkeys, &%{type: "public-key", id: encode(&1.credential_id)}),
      authenticatorSelection: %{
        residentKey: "required",
        requireResidentKey: true,
        userVerification: "required"
      }
    }

    {challenge, options}
  end

  @doc """
  Checks a registration response. Returns the credential for
  `NeuZeit.Accounts.accept_invite/2`.
  """
  def register(%Wax.Challenge{} = challenge, %{
        "response" => %{"attestationObject" => attestation, "clientDataJSON" => client_data}
      })
      when is_binary(attestation) and is_binary(client_data) do
    with {:ok, attestation} <- decode(attestation),
         {:ok, client_data} <- decode(client_data),
         {:ok, {auth_data, _attestation}} <- Wax.register(attestation, client_data, challenge) do
      credential = auth_data.attested_credential_data

      {:ok,
       %{
         credential_id: credential.credential_id,
         public_key: credential.credential_public_key,
         sign_count: auth_data.sign_count
       }}
    else
      error -> rejected("registration", error)
    end
  end

  def register(_challenge, _response), do: rejected("registration", :malformed_response)

  @doc """
  Starts a sign-in. The device offers the passkeys it holds for this site, so
  the person does not type a name.
  """
  def authentication do
    challenge = Wax.new_authentication_challenge(challenge_options())

    options = %{
      challenge: encode(challenge.bytes),
      rpId: challenge.rp_id,
      timeout: @timeout_seconds * 1000,
      userVerification: "required",
      allowCredentials: []
    }

    {challenge, options}
  end

  @doc "Checks a sign-in response. Returns the account the passkey belongs to."
  def authenticate(
        %Wax.Challenge{} = challenge,
        %{
          "rawId" => raw_id,
          "response" => %{
            "authenticatorData" => auth_data,
            "signature" => signature,
            "clientDataJSON" => client_data
          }
        } = credential
      )
      when is_binary(raw_id) and is_binary(auth_data) and is_binary(signature) and
             is_binary(client_data) do
    with {:ok, credential_id} <- decode(raw_id),
         {:ok, passkey} <- find_passkey(credential_id),
         :ok <- check_user_handle(credential["response"]["userHandle"], passkey),
         {:ok, auth_data} <- decode(auth_data),
         {:ok, signature} <- decode(signature),
         {:ok, client_data} <- decode(client_data),
         {:ok, verified} <-
           Wax.authenticate(credential_id, auth_data, signature, client_data, challenge, [
             {credential_id, Passkey.cose_key(passkey)}
           ]),
         {:ok, _passkey} <- Accounts.record_passkey_use(passkey, verified.sign_count) do
      {:ok, passkey.user}
    else
      error -> rejected("sign-in", error)
    end
  end

  def authenticate(_challenge, _response), do: rejected("sign-in", :malformed_response)

  defp challenge_options do
    [
      origin: NeuZeitWeb.Endpoint.url(),
      rp_id: :auto,
      user_verification: "required",
      timeout: @timeout_seconds
    ]
  end

  defp find_passkey(credential_id) do
    case Accounts.get_passkey_by_credential_id(credential_id) do
      nil -> {:error, :unknown_passkey}
      passkey -> {:ok, passkey}
    end
  end

  # A discoverable passkey names its account. It must be the passkey's owner.
  defp check_user_handle(nil, _passkey), do: :ok

  defp check_user_handle(handle, passkey) do
    if decode(handle) == {:ok, Ecto.UUID.dump!(passkey.user_id)},
      do: :ok,
      else: {:error, :user_handle_mismatch}
  end

  defp rejected(ceremony, error) do
    Logger.info("Passkey #{ceremony} rejected: #{describe(error)}")
    {:error, :rejected}
  end

  defp describe({:error, %{__exception__: true} = exception}), do: Exception.message(exception)
  defp describe({:error, reason}), do: inspect(reason)
  defp describe(:error), do: "invalid base64url"
  defp describe(reason), do: inspect(reason)

  defp encode(bytes), do: Base.url_encode64(bytes, padding: false)

  defp decode(value) when is_binary(value), do: Base.url_decode64(value, padding: false)
  defp decode(_value), do: :error
end
