defmodule NeuZeitWeb.SignInController do
  use NeuZeitWeb, :controller

  alias NeuZeitWeb.{Auth, Passkeys}

  # The session keeps the challenge until the browser answers. It is removed on
  # the first answer, so each challenge is checked once.
  @challenge "passkey_authentication"

  def new(conn, _params) do
    if conn.assigns.current_user do
      redirect(conn, to: ~p"/terms")
    else
      render(conn, :new, page_title: gettext("Sign in"))
    end
  end

  def challenge(conn, _params) do
    {challenge, options} = Passkeys.authentication()

    conn
    |> put_session(@challenge, challenge)
    |> json(options)
  end

  def create(conn, params) do
    challenge = get_session(conn, @challenge)
    conn = delete_session(conn, @challenge)

    with %Wax.Challenge{} <- challenge,
         {:ok, user} <- Passkeys.authenticate(challenge, params) do
      {conn, return_to} = Auth.log_in(conn, user)
      json(conn, %{redirect: return_to})
    else
      _rejected ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{
          error:
            gettext(
              "This passkey did not sign you in. Try again, or ask an administrator for a new invitation link."
            )
        })
    end
  end

  def delete(conn, _params), do: Auth.log_out(conn)
end
