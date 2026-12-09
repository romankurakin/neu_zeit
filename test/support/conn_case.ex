defmodule NeuZeitWeb.ConnCase do
  @moduledoc """
  Sets up connection tests with Phoenix helpers and a SQL sandbox.

  Database changes are rolled back after each test. PostgreSQL tests can run
  concurrently with `async: true`.

  The connection is signed in as the administrator and sends the API token.
  Tag a test `:signed_out` for a visitor without either.
  """

  use ExUnit.CaseTemplate

  require Ecto.Query

  using do
    quote do
      @endpoint NeuZeitWeb.Endpoint

      use NeuZeitWeb, :verified_routes

      import Plug.Conn
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
      import NeuZeitWeb.ConnCase
    end
  end

  setup tags do
    NeuZeit.DataCase.setup_sandbox(tags)
    conn = build_conn_with_locale(tags[:locale] || "en")
    {:ok, conn: if(tags[:signed_out], do: conn, else: sign_in(conn))}
  end

  @doc """
  Creates a connection with an English session locale by default.

  Use a locale tag, such as `@tag locale: "ru"`, for translation tests.
  """
  def build_conn_with_locale(locale) do
    Phoenix.ConnTest.build_conn()
    |> Plug.Test.init_test_session(%{"locale" => locale})
  end

  @doc "Signs the connection in as the administrator, or the given account, and adds the API token."
  def sign_in(conn, user \\ NeuZeit.Fixtures.admin_fixture()) do
    conn
    |> Plug.Test.init_test_session(%{"user_token" => NeuZeit.Accounts.create_session_token(user)})
    |> api_authorization()
  end

  @doc """
  Adds a passkey to the signed-in account through the account page's
  endpoints, as the browser script does. Returns the connection and the
  software authenticator that holds the key.
  """
  def add_passkey(conn, label \\ nil, authenticator \\ NeuZeitWeb.VirtualAuthenticator.new()) do
    conn =
      Phoenix.ConnTest.dispatch(
        conn,
        NeuZeitWeb.Endpoint,
        :post,
        "/account/passkeys/challenge",
        %{}
      )

    options = Phoenix.ConnTest.json_response(conn, 200)
    {response, authenticator} = NeuZeitWeb.VirtualAuthenticator.register(authenticator, options)
    response = if label, do: Map.put(response, "label", label), else: response

    conn =
      Phoenix.ConnTest.dispatch(conn, NeuZeitWeb.Endpoint, :post, "/account/passkeys", response)

    {conn, authenticator}
  end

  @doc "Moves every sign-in back by `minutes`, past the limit for changes."
  def age_sign_in(minutes \\ NeuZeit.Accounts.recent_sign_in_minutes() + 1) do
    at = DateTime.utc_now(:second) |> DateTime.shift(minute: -minutes)

    NeuZeit.Accounts.UserToken
    |> Ecto.Query.where(context: "session")
    |> NeuZeit.Repo.update_all(set: [inserted_at: at])
  end

  @doc "A connection that sends the API token, as an API client does."
  def api_conn, do: Phoenix.ConnTest.build_conn() |> api_authorization()

  defp api_authorization(conn) do
    token = Application.fetch_env!(:neu_zeit, :api_token)
    Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> token)
  end
end
