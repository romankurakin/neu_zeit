defmodule NeuZeitWeb.PasskeyController do
  @moduledoc "Adds a passkey to the signed-in administrator's account."
  use NeuZeitWeb, :controller

  alias NeuZeit.Accounts
  alias NeuZeitWeb.Passkeys

  @challenge "passkey_registration"

  plug :require_recent_sign_in

  def challenge(conn, _params) do
    user = %{
      conn.assigns.current_user
      | passkeys: Accounts.list_passkeys(conn.assigns.current_user)
    }

    {challenge, options} = Passkeys.registration(user)

    conn
    |> put_session(@challenge, challenge)
    |> json(options)
  end

  def create(conn, params) do
    challenge = get_session(conn, @challenge)
    conn = delete_session(conn, @challenge)

    with %Wax.Challenge{} <- challenge,
         {:ok, credential} <- Passkeys.register(challenge, params),
         {:ok, _passkey} <-
           Accounts.add_passkey(conn.assigns.current_user, credential, params["label"]) do
      # The account page lists the new passkey. A flash would not survive a
      # JSON answer, which is not a redirect.
      json(conn, %{redirect: ~p"/account"})
    else
      _rejected ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: gettext("The passkey was not added. Try again.")})
    end
  end

  # A stolen session must not add its own passkey.
  defp require_recent_sign_in(conn, _opts) do
    if Accounts.recent_sign_in?(conn.assigns.current_user) do
      conn
    else
      conn
      |> put_status(:forbidden)
      |> json(%{error: gettext("Sign in again to add a passkey, then try once more.")})
      |> halt()
    end
  end
end
