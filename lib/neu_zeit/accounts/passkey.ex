defmodule NeuZeit.Accounts.Passkey do
  @moduledoc """
  A WebAuthn credential. The device keeps the private key; the database keeps
  the public key as a COSE map in external term format. An account may have
  any number of passkeys.
  """
  use NeuZeit.Schema

  schema "passkeys" do
    field :credential_id, :binary
    field :public_key, :binary
    field :sign_count, :integer, default: 0
    field :label, :string
    field :last_used_at, :utc_datetime

    belongs_to :user, NeuZeit.Accounts.User

    timestamps()
  end

  @doc "The COSE public key that Wax verifies signatures with."
  def cose_key(%__MODULE__{public_key: public_key}),
    do: :erlang.binary_to_term(public_key, [:safe])
end
