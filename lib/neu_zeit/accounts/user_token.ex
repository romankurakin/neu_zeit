defmodule NeuZeit.Accounts.UserToken do
  @moduledoc """
  A secret that stands for the account. The database keeps only its SHA-256
  hash, so a copy of the database signs nobody in.

  - `login`: the sign-in link in a letter. It works once, for 15 minutes.
  - `session`: a browser sign-in. It lasts 14 days or until sign-out.
  """
  use NeuZeit.Schema

  schema "user_tokens" do
    field :context, :string
    field :token_hash, :binary

    belongs_to :user, NeuZeit.Accounts.User

    timestamps(updated_at: false)
  end

  @doc "Returns a new raw token and the record that stores its hash."
  def build(user, context) when context in ["login", "session"] do
    raw = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
    {raw, %__MODULE__{user_id: user.id, context: context, token_hash: hash(raw)}}
  end

  def hash(raw) when is_binary(raw), do: :crypto.hash(:sha256, raw)
end
