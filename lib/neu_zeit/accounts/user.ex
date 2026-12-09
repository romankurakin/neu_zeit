defmodule NeuZeit.Accounts.User do
  @moduledoc """
  An administrator. Every account may change all data; there are no roles.
  """
  use NeuZeit.Schema

  import Ecto.Changeset

  schema "users" do
    field :email, :string
    # When the current session signed in, read from its token.
    field :authenticated_at, :utc_datetime, virtual: true

    has_many :passkeys, NeuZeit.Accounts.Passkey

    timestamps()
  end

  def changeset(user, attrs) do
    user
    |> cast(attrs, [:email])
    |> update_change(:email, &normalize_email/1)
    |> validate_required([:email])
    |> validate_length(:email, max: 160)
    |> validate_format(:email, ~r/\A[^@\s]+@[^@\s]+\z/)
    |> unique_constraint(:email)
  end

  @doc "Emails are compared without case and surrounding spaces."
  def normalize_email(email) when is_binary(email),
    do: email |> String.trim() |> String.downcase()
end
