defmodule NeuZeitWeb.Auth do
  @moduledoc """
  Browser sign-in for the administrator.

  The session cookie holds a session token and the database keeps its hash,
  so signing out ends that sign-in at once. Every request reads the account
  again: a sign-in ends when `ADMIN_EMAIL` names another address.
  """
  use NeuZeitWeb, :verified_routes
  use Gettext, backend: NeuZeitWeb.Gettext

  import Plug.Conn
  import Phoenix.Controller

  alias NeuZeit.Accounts

  @doc "Plug: assigns the signed-in administrator, or nil."
  def fetch_current_user(conn, _opts) do
    assign(conn, :current_user, session_user(get_session(conn)))
  end

  @doc "Plug: sends a visitor who is not signed in to the sign-in page."
  def require_user(conn, _opts) do
    if conn.assigns.current_user do
      conn
    else
      conn
      |> store_return_to()
      |> redirect(to: ~p"/sign-in")
      |> halt()
    end
  end

  @doc """
  Checks the sign-in again when a LiveView connects, since the socket does
  not pass through the router's plugs.
  """
  def on_mount(:require_user, _params, session, socket) do
    socket = Phoenix.Component.assign_new(socket, :current_user, fn -> session_user(session) end)

    if socket.assigns.current_user do
      {:cont, socket}
    else
      {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/sign-in")}
    end
  end

  @doc """
  Signs the administrator in with a new session ID. Returns the connection and
  the page the person tried to open, or the term list.
  """
  def log_in(conn, user) do
    return_to = get_session(conn, :user_return_to) || ~p"/terms"

    # Signing in again, to confirm a change, replaces the session.
    if old_token = get_session(conn, :user_token), do: Accounts.delete_session_token(old_token)

    token = Accounts.create_session_token(user)

    conn =
      conn
      |> renew_session()
      |> put_session(:user_token, token)
      |> put_session(:live_socket_id, socket_id(token))
      |> assign(:current_user, user)

    {conn, return_to}
  end

  @doc "Ends this sign-in and disconnects its open LiveViews."
  def log_out(conn) do
    if token = get_session(conn, :user_token) do
      Accounts.delete_session_token(token)
      NeuZeitWeb.Endpoint.broadcast(socket_id(token), "disconnect", %{})
    end

    conn
    |> renew_session()
    |> put_flash(:info, gettext("You have signed out."))
    |> redirect(to: ~p"/sign-in")
  end

  @doc """
  Remembers a page to open after the next sign-in. Only paths on this site
  are kept.
  """
  def put_return_to(conn, "/" <> _rest = path) do
    if String.starts_with?(path, "//") or String.contains?(path, "\\"),
      do: conn,
      else: put_session(conn, :user_return_to, path)
  end

  def put_return_to(conn, _path), do: conn

  @doc "Disconnects the open pages of sessions, given the stored token hashes."
  def disconnect_sessions(token_hashes) do
    for hash <- token_hashes do
      NeuZeitWeb.Endpoint.broadcast(socket_id_for_hash(hash), "disconnect", %{})
    end

    :ok
  end

  defp session_user(%{"user_token" => token}), do: Accounts.get_user_by_session_token(token)
  defp session_user(_session), do: nil

  # A new session ID defeats session fixation. The interface language stays.
  defp renew_session(conn) do
    locale = get_session(conn, "locale")
    delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session("locale", locale)
  end

  defp store_return_to(%{method: "GET"} = conn),
    do: put_session(conn, :user_return_to, current_path(conn))

  defp store_return_to(conn), do: conn

  # The topic names the session by the hash the database stores, so it does
  # not repeat the secret and removing an account can reach its sessions.
  defp socket_id(token), do: socket_id_for_hash(:crypto.hash(:sha256, token))

  defp socket_id_for_hash(hash), do: "users_sessions:" <> Base.url_encode64(hash, padding: false)
end
