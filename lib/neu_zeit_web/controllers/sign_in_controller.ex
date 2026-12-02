defmodule NeuZeitWeb.SignInController do
  use NeuZeitWeb, :controller

  alias NeuZeit.Accounts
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

  @doc "Sends a sign-in link. The answer is the same for every address."
  def send_link(conn, params) do
    if is_binary(params["email"]) do
      Accounts.deliver_login_link(params["email"], fn token ->
        url(~p"/sign-in/link/#{token}")
      end)
    end

    conn
    |> put_flash(
      :info,
      gettext(
        "If this address may sign in, a link is on its way. It works once, for %{minutes} minutes.",
        minutes: Accounts.login_validity_minutes()
      )
    )
    |> redirect(to: ~p"/sign-in")
  end

  # Opening the link only shows a button. Mail scanners that open links
  # would otherwise use up the single-use token.
  def confirm(conn, %{"token" => token}) do
    case Accounts.get_user_by_login_token(token) do
      nil -> invalid_link(conn)
      user -> render(conn, :confirm, page_title: gettext("Sign in"), user: user, token: token)
    end
  end

  def use_link(conn, %{"token" => token}) do
    case Accounts.use_login_token(token) do
      {:ok, user} ->
        {conn, return_to} = Auth.log_in(conn, user)
        redirect(conn, to: return_to)

      {:error, :invalid_link} ->
        invalid_link(conn)
    end
  end

  def challenge(conn, _params) do
    {challenge, options} = Passkeys.authentication()

    conn
    |> put_session(@challenge, challenge)
    |> json(options)
  end

  def passkey(conn, params) do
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
            gettext("This passkey did not sign you in. Try again, or ask for a link by email.")
        })
    end
  end

  def delete(conn, _params), do: Auth.log_out(conn)

  defp invalid_link(conn) do
    conn
    |> put_status(:not_found)
    |> render(:invalid_link, page_title: gettext("Sign in"))
  end
end
