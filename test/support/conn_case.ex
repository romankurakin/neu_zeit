defmodule NeuZeitWeb.ConnCase do
  @moduledoc """
  Sets up connection tests with Phoenix helpers and a SQL sandbox.

  Database changes are rolled back after each test. PostgreSQL tests can run
  concurrently with `async: true`.

  The connection is signed in as a new administrator and sends the API token.
  Tag a test `:signed_out` for a visitor without either.
  """

  use ExUnit.CaseTemplate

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

  @doc "Signs the connection in as the administrator, or a new one, and adds the API token."
  def sign_in(conn, user \\ NeuZeit.Fixtures.user_fixture()) do
    conn
    |> Plug.Test.init_test_session(%{
      "user_id" => user.id,
      "signed_in_at" => System.os_time(:second)
    })
    |> api_authorization()
  end

  @doc "A connection that sends the API token, as an API client does."
  def api_conn, do: Phoenix.ConnTest.build_conn() |> api_authorization()

  defp api_authorization(conn) do
    token = Application.fetch_env!(:neu_zeit, :api_token)
    Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> token)
  end
end
