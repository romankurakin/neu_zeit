defmodule NeuZeitWeb.AdministratorLiveTest do
  use NeuZeitWeb.ConnCase, async: true

  import NeuZeit.Fixtures, only: [admin_fixture: 0, user_fixture: 1]

  alias NeuZeit.Accounts

  test "lists administrators and keeps you and ADMIN_EMAIL", %{conn: conn} do
    admin = admin_fixture()
    other = user_fixture(%{email: "other@example.com"})
    {:ok, view, _html} = live(conn, ~p"/administrators")

    assert has_element?(view, "#admin-#{admin.id}", "admin@example.com")
    assert has_element?(view, "#admin-#{admin.id} .badge", "you")
    assert has_element?(view, "#admin-#{admin.id} button[disabled]", "Remove")
    assert has_element?(view, "#admin-#{other.id} button:not([disabled])", "Remove")

    # Signed in as another administrator, the ADMIN_EMAIL account still stays.
    {:ok, view, _html} = build_conn() |> sign_in(other) |> live(~p"/administrators")

    assert view |> element("#admin-#{admin.id} button") |> render() =~
             "ADMIN_EMAIL on the server names this address."
  end

  test "adds an address that may then ask for a sign-in link", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/administrators")

    view
    |> form("#add-administrator-form", admin: %{email: " New@Example.com "})
    |> render_submit()

    assert render(view) =~ "new@example.com may now sign in"
    assert has_element?(view, "#administrators td", "new@example.com")
    # A fresh field replaces the one that held the address.
    assert has_element?(view, "#admin-email-1")
    refute has_element?(view, "#admin-email-0")

    Accounts.deliver_login_link("new@example.com", &("https://neuzeit.example/" <> &1))
    assert_received {:email, %{to: [{"", "new@example.com"}]}}
  end

  test "names why an address was not added", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/administrators")

    assert view |> form("#add-administrator-form", admin: %{email: "nobody"}) |> render_submit() =~
             "Check the format."

    assert view
           |> form("#add-administrator-form", admin: %{email: "admin@example.com"})
           |> render_submit() =~ "This value is already used."
  end

  test "removes an administrator and disconnects their pages at once", %{conn: conn} do
    other = user_fixture(%{email: "other@example.com"})
    token = Accounts.create_session_token(other)
    topic = "users_sessions:" <> Base.url_encode64(:crypto.hash(:sha256, token), padding: false)
    NeuZeitWeb.Endpoint.subscribe(topic)

    {:ok, view, _html} = live(conn, ~p"/administrators")
    view |> element("#admin-#{other.id} button", "Remove") |> render_click()
    assert render(view) =~ "Remove other@example.com?"
    view |> element("[role=alertdialog] button", "Remove") |> render_click()

    assert render(view) =~ "other@example.com can no longer sign in."
    refute has_element?(view, "#admin-#{other.id}")
    assert Accounts.get_user_by_session_token(token) == nil
    assert_receive %Phoenix.Socket.Broadcast{topic: ^topic, event: "disconnect"}
  end

  test "needs a recent sign-in for changes", %{conn: conn} do
    other = user_fixture(%{email: "other@example.com"})
    age_sign_in()
    {:ok, view, _html} = live(conn, ~p"/administrators")

    assert has_element?(
             view,
             "#recent-sign-in-notice a[href='/sign-in?return_to=%2Fadministrators']"
           )

    assert has_element?(view, "#add-administrator-form button[disabled]")

    # A page left open past the limit still refuses.
    view |> form("#add-administrator-form", admin: %{email: "new@example.com"}) |> render_submit()
    assert render(view) =~ "Sign in again to change administrators."

    refute Enum.any?(Accounts.list_admins(), fn {admin, _count} ->
             admin.email == "new@example.com"
           end)

    render_click(view, "remove_prompt", %{"id" => other.id})
    render_click(view, "remove_confirm", %{})
    assert has_element?(view, "#admin-#{other.id}")
  end

  @tag :signed_out
  test "needs a sign-in", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, ~p"/administrators")
  end
end
