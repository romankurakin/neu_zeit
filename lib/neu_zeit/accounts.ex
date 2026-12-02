defmodule NeuZeit.Accounts do
  @moduledoc """
  Administrator accounts and their passkeys.

  Nobody signs up. `bin/invite` on the server prints an invitation link;
  opening it creates a passkey for the account. There are no passwords. The
  database keeps passkey public keys and the SHA-256 hash of the invitation
  token, so a copy of it signs nobody in.
  """
  import Ecto.Query, warn: false

  alias NeuZeit.Accounts.{Passkey, User}
  alias NeuZeit.Repo

  @invite_validity {7, :day}

  def get_user(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get(User, id)
      :error -> nil
    end
  end

  @doc """
  Issues an invitation link token for the named account and creates the
  account if it does not exist. A new token replaces the earlier one.

  An existing account keeps its passkeys: the link adds one more, for a new
  device or a lost passkey.

  Returns `{:ok, user, raw_token}`. Only the hash of the token is stored.
  """
  def invite(name) when is_binary(name) do
    raw = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
    {amount, unit} = @invite_validity

    invite = [
      invite_token_hash: hash(raw),
      invite_expires_at: DateTime.utc_now(:second) |> DateTime.shift([{unit, amount}])
    ]

    name = String.trim(name)

    Repo.transact(fn ->
      # PostgreSQL lowers both sides, as the unique index on lower(name) does.
      existing =
        Repo.one(from u in User, where: fragment("lower(?) = lower(?)", u.name, ^name))

      changeset =
        if existing,
          do: Ecto.Changeset.change(existing),
          else: User.changeset(%User{}, %{name: name})

      changeset |> Ecto.Changeset.change(invite) |> Repo.insert_or_update()
    end)
    |> case do
      {:ok, user} -> {:ok, user, raw}
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc "Returns the account with a valid invitation token, with its passkeys."
  def get_user_by_invite(raw) when is_binary(raw) do
    Repo.one(from u in valid_invite(raw), preload: :passkeys)
  end

  def get_user_by_invite(_raw), do: nil

  @doc """
  Uses an invitation token once: clears it and stores the passkey.

  `credential` holds the `:credential_id`, the COSE `:public_key` and the
  `:sign_count` that the registration ceremony verified.
  """
  def accept_invite(raw, credential) when is_binary(raw) do
    Repo.transact(fn ->
      # Clears and returns in one statement, so two requests cannot both use the link.
      case Repo.update_all(
             from(u in valid_invite(raw), select: u),
             set: [invite_token_hash: nil, invite_expires_at: nil]
           ) do
        {1, [user]} ->
          with {:ok, _passkey} <- insert_passkey(user, credential), do: {:ok, user}

        {0, []} ->
          {:error, :invalid_invite}
      end
    end)
  end

  @doc "Finds a passkey and its account by WebAuthn credential ID."
  def get_passkey_by_credential_id(credential_id) when is_binary(credential_id) do
    Repo.one(from p in Passkey, where: p.credential_id == ^credential_id, preload: :user)
  end

  @doc """
  Records a verified sign-in. Rejects a signature counter that did not grow,
  a sign of a cloned authenticator. Synced passkeys always report 0 and pass.
  """
  def record_passkey_use(%Passkey{} = passkey, sign_count) when is_integer(sign_count) do
    if passkey.sign_count > 0 and sign_count <= passkey.sign_count do
      {:error, :sign_count}
    else
      passkey
      |> Ecto.Changeset.change(sign_count: sign_count, last_used_at: DateTime.utc_now(:second))
      |> Repo.update()
    end
  end

  defp insert_passkey(user, credential) do
    %Passkey{
      user_id: user.id,
      credential_id: Map.fetch!(credential, :credential_id),
      public_key: :erlang.term_to_binary(Map.fetch!(credential, :public_key)),
      sign_count: Map.get(credential, :sign_count, 0)
    }
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint(:credential_id)
    |> Repo.insert()
  end

  defp valid_invite(raw) do
    from u in User,
      where: u.invite_token_hash == ^hash(raw) and u.invite_expires_at > ^DateTime.utc_now()
  end

  defp hash(raw), do: :crypto.hash(:sha256, raw)
end
