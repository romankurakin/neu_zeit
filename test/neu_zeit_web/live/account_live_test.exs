defmodule NeuZeitWeb.AccountLiveTest do
  use NeuZeitWeb.ConnCase, async: true

  alias NeuZeitWeb.VirtualAuthenticator

  test "shows the address and every passkey", %{conn: conn} do
    for label <- ["MacBook", "iPhone", nil] do
      {added, _authenticator} = add_passkey(conn, label)
      assert json_response(added, 200) == %{"redirect" => "/account"}
    end

    {:ok, view, html} = live(conn, ~p"/account")

    assert html =~ "admin@example.com"
    assert view |> element("#passkeys") |> render() =~ "MacBook"
    assert has_element?(view, "#passkeys td", "iPhone")
    assert has_element?(view, "#passkeys td", "Passkey")
    assert view |> element("#passkeys") |> render() |> String.split("<tr") |> length() == 5
  end

  test "keeps a new passkey off a device that already holds one", %{conn: conn} do
    {_conn, authenticator} = add_passkey(conn)

    options = conn |> post(~p"/account/passkeys/challenge", %{}) |> json_response(200)
    credential_id = Base.url_encode64(authenticator.credential_id, padding: false)

    assert options["excludeCredentials"] == [%{"type" => "public-key", "id" => credential_id}]
    assert options["user"]["name"] == "admin@example.com"
    assert options["rp"]["id"] == "localhost"

    assert options["authenticatorSelection"] == %{
             "residentKey" => "required",
             "requireResidentKey" => true,
             "userVerification" => "required"
           }
  end

  test "deletes the last passkey too", %{conn: conn} do
    {_conn, _authenticator} = add_passkey(conn, "MacBook")
    {:ok, view, _html} = live(conn, ~p"/account")

    view |> element("#passkeys button", "Delete") |> render_click()
    assert render(view) =~ "Delete MacBook?"
    view |> element("[role=alertdialog] button", "Delete") |> render_click()

    assert render(view) =~ "No passkeys yet"
    assert render(view) =~ "It no longer signs in."
  end

  test "refuses a passkey created for another site", %{conn: conn} do
    {conn, _authenticator} =
      add_passkey(conn, nil, VirtualAuthenticator.new(origin: "https://elsewhere.example"))

    assert json_response(conn, 422)["error"] =~ "not added"
  end

  test "needs a recent sign-in to change passkeys", %{conn: conn} do
    {_conn, _authenticator} = add_passkey(conn, "MacBook")
    [passkey] = NeuZeit.Accounts.list_passkeys(NeuZeit.Fixtures.admin_fixture())
    age_sign_in()

    {:ok, view, _html} = live(conn, ~p"/account")
    assert has_element?(view, "#recent-sign-in-notice a[href='/sign-in?return_to=%2Faccount']")
    assert has_element?(view, "#passkey-register[disabled]")
    assert has_element?(view, "#passkeys button[disabled]", "Delete")

    # A page left open past the limit still refuses.
    render_click(view, "delete_prompt", %{"id" => passkey.id})
    assert render_click(view, "delete_confirm", %{}) =~ "Sign in again to change passkeys."
    assert has_element?(view, "#passkeys td", "MacBook")

    conn = post(conn, ~p"/account/passkeys/challenge", %{})
    assert json_response(conn, 403)["error"] =~ "Sign in again"
  end

  @tag :signed_out
  test "needs a sign-in", %{conn: conn} do
    assert conn |> post(~p"/account/passkeys/challenge", %{}) |> redirected_to() == ~p"/sign-in"
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, ~p"/account")
  end
end
