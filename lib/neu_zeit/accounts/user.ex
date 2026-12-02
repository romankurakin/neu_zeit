defmodule NeuZeit.Accounts.User do
  @moduledoc """
  An administrator. Every account can change all data; there are no roles.
  """
  use NeuZeit.Schema

  import Ecto.Changeset

  schema "users" do
    field :name, :string
    field :invite_token_hash, :binary, redact: true
    field :invite_expires_at, :utc_datetime

    has_many :passkeys, NeuZeit.Accounts.Passkey

    timestamps()
  end

  def changeset(user, attrs) do
    user
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 100)
    |> unique_constraint(:name, name: :users_name_index)
  end
end
