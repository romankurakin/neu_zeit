defmodule NeuZeit.Accounts do
  @moduledoc """
  Administrator accounts, their sign-in links, sessions and passkeys.

  Every account is an administrator; there are no roles. `ADMIN_EMAIL` names
  the first one: its account is created the first time a sign-in link goes
  to that address, and it cannot be removed in the interface, so somebody can
  always sign in. Administrators add and remove the other addresses. Nobody
  signs up.

  A passkey signs in without a letter; an account may have any number of
  them. Changing administrators or passkeys needs a sign-in from the last 10
  minutes, so a stolen session cannot add its own way in.

  The database keeps passkey public keys and SHA-256 hashes of tokens, never
  a secret that signs anyone in.
  """
  import Ecto.Query, warn: false

  alias NeuZeit.Accounts.{Passkey, User, UserNotifier, UserToken}
  alias NeuZeit.Repo

  @login_validity_minutes 15
  @session_validity_days 14
  @recent_sign_in_minutes 10
  # One letter a minute is enough, and a stranger cannot flood an inbox.
  @login_resend_seconds 60

  def login_validity_minutes, do: @login_validity_minutes
  def session_validity_days, do: @session_validity_days
  def recent_sign_in_minutes, do: @recent_sign_in_minutes

  ## Administrators

  @doc "The first administrator's address from `ADMIN_EMAIL`, or nil."
  def admin_email do
    case Application.get_env(:neu_zeit, :admin_email) do
      email when is_binary(email) and email != "" -> User.normalize_email(email)
      _unset -> nil
    end
  end

  @doc "Returns the `ADMIN_EMAIL` account, creating it on first use. Nil without `ADMIN_EMAIL`."
  def configured_admin do
    with email when is_binary(email) <- admin_email() do
      {:ok, _user} =
        %User{}
        |> User.changeset(%{email: email})
        |> Repo.insert(on_conflict: :nothing, conflict_target: :email)

      Repo.get_by!(User, email: email)
    end
  end

  @doc "Whether this is the `ADMIN_EMAIL` account, which the interface cannot remove."
  def configured_admin?(%User{email: email}), do: email == admin_email()

  @doc "Administrators by address, each with the number of its passkeys."
  def list_admins do
    Repo.all(
      from u in User,
        left_join: p in assoc(u, :passkeys),
        group_by: u.id,
        order_by: u.email,
        select: {u, count(p.id)}
    )
  end

  def change_admin(attrs \\ %{}), do: User.changeset(%User{}, attrs)

  @doc "Lets another address sign in. Its owner then asks for a link on the sign-in page."
  def add_admin(attrs), do: %User{} |> User.changeset(attrs) |> Repo.insert()

  @doc """
  Removes an administrator with its passkeys and sessions. An administrator
  cannot remove their own account or the `ADMIN_EMAIL` one.

  Returns the hashes of the removed sessions, so their open pages can be
  disconnected.
  """
  def remove_admin(%User{id: id}, %User{id: id}), do: {:error, :own_account}

  def remove_admin(%User{}, %User{} = user) do
    if configured_admin?(user) do
      {:error, :configured_admin}
    else
      Repo.transact(fn ->
        hashes = Repo.all(from t in user_tokens(user, "session"), select: t.token_hash)
        with {:ok, _user} <- Repo.delete(user), do: {:ok, hashes}
      end)
    end
  end

  @doc """
  Whether the account signed in within the last 10 minutes, by link or
  passkey. Changing administrators and passkeys requires it.
  """
  def recent_sign_in?(%User{authenticated_at: %DateTime{} = at}),
    do: DateTime.diff(DateTime.utc_now(), at, :minute) < @recent_sign_in_minutes

  def recent_sign_in?(%User{}), do: false

  ## Sign-in links

  @doc """
  Sends a sign-in link to an administrator's address, at most once a minute.
  Answers `:ok` in every case, so the reply does not tell whether an address
  may sign in.
  """
  def deliver_login_link(email, url_fun) when is_binary(email) and is_function(url_fun, 1) do
    email = User.normalize_email(email)

    user =
      if email == admin_email(),
        do: configured_admin(),
        else: Repo.get_by(User, email: email)

    with %User{} <- user, false <- recent_login_link?(user) do
      UserNotifier.deliver_login_link(user, url_fun.(create_login_token(user)))
    end

    :ok
  end

  @doc "Creates a sign-in link token without sending it, for `bin/sign-in-link`."
  def create_login_token(%User{} = user) do
    {raw, token} = UserToken.build(user, "login")
    Repo.insert!(token)
    raw
  end

  @doc "Returns the administrator whose valid sign-in link this is, or nil."
  def get_user_by_login_token(raw), do: user_by_token(raw, "login")

  @doc """
  Uses a sign-in link once. Every other link of the account stops working too.
  """
  def use_login_token(raw) do
    Repo.transact(fn ->
      with %User{} = user <- get_user_by_login_token(raw) do
        {count, _} = Repo.delete_all(user_tokens(user, "login"))
        # Another request used the link between the read and the delete.
        if count > 0, do: {:ok, user}, else: {:error, :invalid_link}
      else
        nil -> {:error, :invalid_link}
      end
    end)
  end

  defp recent_login_link?(user) do
    since = DateTime.add(DateTime.utc_now(), -@login_resend_seconds)
    Repo.exists?(from t in user_tokens(user, "login"), where: t.inserted_at > ^since)
  end

  ## Sessions

  @doc "Starts a browser session and deletes expired tokens."
  def create_session_token(%User{} = user) do
    Repo.delete_all(
      from t in UserToken,
        where:
          (t.context == "login" and t.inserted_at <= ago(@login_validity_minutes, "minute")) or
            (t.context == "session" and t.inserted_at <= ago(@session_validity_days, "day"))
    )

    {raw, token} = UserToken.build(user, "session")
    Repo.insert!(token)
    raw
  end

  @doc "Returns the session's administrator, with the sign-in time in `:authenticated_at`."
  def get_user_by_session_token(raw), do: user_by_token(raw, "session")

  def delete_session_token(raw) when is_binary(raw) do
    Repo.delete_all(from t in UserToken, where: t.token_hash == ^UserToken.hash(raw))
    :ok
  end

  def delete_session_token(_raw), do: :ok

  ## Passkeys

  def list_passkeys(%User{} = user) do
    Repo.all(from p in Passkey, where: p.user_id == ^user.id, order_by: p.inserted_at)
  end

  @doc """
  Adds a passkey to the account. `credential` holds the `:credential_id`, the
  COSE `:public_key` and the `:sign_count` that the registration verified.
  """
  def add_passkey(%User{} = user, credential, label \\ nil) do
    %Passkey{
      user_id: user.id,
      credential_id: Map.fetch!(credential, :credential_id),
      public_key: :erlang.term_to_binary(Map.fetch!(credential, :public_key)),
      sign_count: Map.get(credential, :sign_count, 0),
      label: clean_label(label)
    }
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.validate_length(:label, max: 100)
    |> Ecto.Changeset.unique_constraint(:credential_id)
    |> Repo.insert()
  end

  @doc "Deletes a passkey. The last one may go too: a sign-in link still works."
  def delete_passkey(%User{} = user, passkey_id) do
    case Repo.delete_all(from p in Passkey, where: p.user_id == ^user.id and p.id == ^passkey_id) do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  @doc "Finds a passkey and its administrator by WebAuthn credential ID."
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

  ## Tokens

  defp user_tokens(user, context),
    do: from(t in UserToken, where: t.user_id == ^user.id and t.context == ^context)

  defp user_by_token(raw, context) when is_binary(raw) do
    query =
      from t in UserToken,
        join: u in assoc(t, :user),
        where: t.token_hash == ^UserToken.hash(raw) and t.context == ^context,
        select: %{u | authenticated_at: t.inserted_at}

    query =
      case context do
        "login" -> where(query, [t], t.inserted_at > ago(@login_validity_minutes, "minute"))
        "session" -> where(query, [t], t.inserted_at > ago(@session_validity_days, "day"))
      end

    Repo.one(query)
  end

  defp user_by_token(_raw, _context), do: nil

  defp clean_label(label) when is_binary(label) do
    case String.trim(label) do
      "" -> nil
      label -> label
    end
  end

  defp clean_label(_label), do: nil
end
