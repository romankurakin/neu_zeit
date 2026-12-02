defmodule NeuZeitWeb.InviteController do
  use NeuZeitWeb, :controller

  alias NeuZeit.Accounts
  alias NeuZeitWeb.{Auth, Passkeys}

  @challenge "passkey_registration"

  def show(conn, %{"token" => token}) do
    case Accounts.get_user_by_invite(token) do
      nil ->
        conn
        |> put_status(:not_found)
        |> render(:invalid, page_title: gettext("Invitation link"))

      user ->
        render(conn, :show, page_title: gettext("Invitation link"), user: user, token: token)
    end
  end

  def challenge(conn, %{"token" => token}) do
    case Accounts.get_user_by_invite(token) do
      nil ->
        invalid_link(conn)

      user ->
        {challenge, options} = Passkeys.registration(user)

        conn
        |> put_session(@challenge, challenge)
        |> json(options)
    end
  end

  def create(conn, %{"token" => token} = params) do
    challenge = get_session(conn, @challenge)
    conn = delete_session(conn, @challenge)

    with %Wax.Challenge{} <- challenge,
         {:ok, credential} <- Passkeys.register(challenge, params),
         {:ok, user} <- Accounts.accept_invite(token, credential) do
      {conn, return_to} = Auth.log_in(conn, user)
      json(conn, %{redirect: return_to})
    else
      {:error, :invalid_invite} ->
        invalid_link(conn)

      _rejected ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: gettext("The passkey was not created. Try again.")})
    end
  end

  defp invalid_link(conn) do
    conn
    |> put_status(:not_found)
    |> json(%{error: invalid_link_message()})
  end

  def invalid_link_message,
    do:
      gettext(
        "This invitation link was already used or has expired. Ask an administrator for a new one."
      )
end
