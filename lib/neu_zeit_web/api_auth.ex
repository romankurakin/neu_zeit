defmodule NeuZeitWeb.ApiAuth do
  @moduledoc """
  Requires `Authorization: Bearer <token>` on every API request.

  The token is the `API_TOKEN` environment variable. Without it the API
  answers every request with 401.
  """
  import Plug.Conn

  alias NeuZeitWeb.Problem

  def init(opts), do: opts

  def call(conn, _opts) do
    token = bearer_token(conn)
    expected = Application.get_env(:neu_zeit, :api_token)

    if is_binary(token) and is_binary(expected) and expected != "" and
         Plug.Crypto.secure_compare(token, expected) do
      conn
    else
      unauthorized(conn, token)
    end
  end

  defp bearer_token(conn) do
    with [value] <- get_req_header(conn, "authorization"),
         [scheme, token] <- String.split(value, " ", parts: 2, trim: true),
         "bearer" <- String.downcase(scheme) do
      String.trim(token)
    else
      _missing -> nil
    end
  end

  defp unauthorized(conn, nil) do
    conn
    |> put_resp_header("www-authenticate", ~s(Bearer realm="NeuZeit"))
    |> Problem.send(
      :unauthorized,
      Problem.type(:unauthorized),
      "Unauthorized",
      "Send the API token in the Authorization header: Bearer <token>."
    )
    |> halt()
  end

  defp unauthorized(conn, _token) do
    conn
    |> put_resp_header("www-authenticate", ~s(Bearer realm="NeuZeit", error="invalid_token"))
    |> Problem.send(
      :unauthorized,
      Problem.type(:unauthorized),
      "Unauthorized",
      "The API token is not valid."
    )
    |> halt()
  end
end
