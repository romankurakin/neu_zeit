defmodule NeuZeitWeb.Auth do
  @moduledoc """
  Browser sign-in for administrators.

  The signed session cookie holds the account ID and the sign-in time. Every
  request reads the account again, so a deleted account loses access at once.
  A sign-in lasts 14 days.
  """
  use NeuZeitWeb, :verified_routes
  use Gettext, backend: NeuZeitWeb.Gettext

  import Plug.Conn
  import Phoenix.Controller

  alias NeuZeit.Accounts

  @max_age_seconds 14 * 24 * 60 * 60

  def max_age_seconds, do: @max_age_seconds

  @doc "Plug: assigns the signed-in account, or nil."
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
  Checks the account again when a LiveView connects, since the socket does not
  pass through the router's plugs.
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
  Signs the account in with a new session ID. Returns the connection and the
  page the person tried to open, or the term list.
  """
  def log_in(conn, user) do
    return_to = get_session(conn, :user_return_to) || ~p"/terms"

    conn =
      conn
      |> renew_session()
      |> put_session(:user_id, user.id)
      |> put_session(:signed_in_at, System.os_time(:second))
      |> put_session(:live_socket_id, socket_id(user))
      |> assign(:current_user, user)

    {conn, return_to}
  end

  @doc "Signs out and disconnects the account's open LiveViews."
  def log_out(conn) do
    if socket_id = get_session(conn, :live_socket_id) do
      NeuZeitWeb.Endpoint.broadcast(socket_id, "disconnect", %{})
    end

    conn
    |> renew_session()
    |> put_flash(:info, gettext("You have signed out."))
    |> redirect(to: ~p"/sign-in")
  end

  defp session_user(%{"user_id" => id, "signed_in_at" => signed_in_at})
       when is_integer(signed_in_at) do
    if System.os_time(:second) - signed_in_at < @max_age_seconds, do: Accounts.get_user(id)
  end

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

  defp socket_id(user), do: "users_sockets:#{user.id}"
end
