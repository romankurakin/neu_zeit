defmodule NeuZeitWeb.PasskeySignInTest do
  use NeuZeitWeb.ConnCase, async: true

  alias NeuZeit.Accounts
  alias NeuZeitWeb.VirtualAuthenticator

  @moduletag :signed_out

  defp ceremony_options(conn, path) do
    conn = post(conn, path, %{})
    {conn, json_response(conn, 200)}
  end

  # Opens the invitation link and creates a passkey, as the browser script does.
  defp register(conn, token, authenticator \\ VirtualAuthenticator.new()) do
    {conn, options} = ceremony_options(conn, ~p"/invites/#{token}/challenge")
    {response, authenticator} = VirtualAuthenticator.register(authenticator, options)
    {post(conn, ~p"/invites/#{token}", response), authenticator}
  end

  defp sign_in_with(conn, authenticator, opts \\ []) do
    {conn, options} = ceremony_options(conn, ~p"/sign-in/challenge")
    post(conn, ~p"/sign-in", VirtualAuthenticator.sign_in(authenticator, options, opts))
  end

  defp registered_passkey do
    {:ok, user, token} = Accounts.invite("Anna")
    {_conn, authenticator} = register(build_conn(), token)
    {user, authenticator}
  end

  describe "an invitation link" do
    test "creates a passkey, signs in and then stops working", %{conn: conn} do
      {:ok, user, token} = Accounts.invite("Anna")
      assert conn |> get(~p"/invites/#{token}") |> html_response(200) =~ "Anna"

      {_conn, options} = ceremony_options(conn, ~p"/invites/#{token}/challenge")
      assert options["user"]["name"] == "Anna"
      assert options["rp"]["id"] == "localhost"
      assert options["excludeCredentials"] == []

      assert options["authenticatorSelection"] == %{
               "residentKey" => "required",
               "requireResidentKey" => true,
               "userVerification" => "required"
             }

      {conn, _authenticator} = register(conn, token)
      assert json_response(conn, 200) == %{"redirect" => "/terms"}
      assert get_session(conn, :user_id) == user.id
      assert conn |> get(~p"/terms") |> html_response(200) =~ "Terms"

      assert build_conn() |> get(~p"/invites/#{token}") |> html_response(404) =~
               "already used or has expired"

      assert build_conn() |> post(~p"/invites/#{token}/challenge") |> json_response(404)
    end

    test "for an account with a passkey keeps that passkey out of the new one", %{conn: conn} do
      {_user, authenticator} = registered_passkey()
      {:ok, _user, token} = Accounts.invite("Anna")

      {_conn, options} = ceremony_options(conn, ~p"/invites/#{token}/challenge")
      credential_id = Base.url_encode64(authenticator.credential_id, padding: false)
      assert options["excludeCredentials"] == [%{"type" => "public-key", "id" => credential_id}]
    end

    test "refuses a passkey created for another site", %{conn: conn} do
      {:ok, user, token} = Accounts.invite("Anna")

      {conn, _authenticator} =
        register(conn, token, VirtualAuthenticator.new(origin: "https://elsewhere.example"))

      assert json_response(conn, 422)["error"] =~ "not created"
      refute get_session(conn, :user_id)
      # The link still works for a second attempt.
      assert Accounts.get_user_by_invite(token).id == user.id
    end

    test "that is unknown shows how to get a new one", %{conn: conn} do
      assert conn |> get(~p"/invites/unknown") |> html_response(404) =~ "Ask an administrator"
    end
  end

  describe "signing in" do
    test "returns to the page first asked for", %{conn: conn} do
      {user, authenticator} = registered_passkey()

      conn = get(conn, ~p"/terms/new")
      assert redirected_to(conn) == ~p"/sign-in"

      conn = sign_in_with(conn, authenticator)
      assert json_response(conn, 200) == %{"redirect" => "/terms/new"}
      assert get_session(conn, :user_id) == user.id
      assert conn |> get(~p"/terms") |> html_response(200) =~ "Terms"
    end

    test "offers every passkey of the site and requires user verification", %{conn: conn} do
      {_conn, options} = ceremony_options(conn, ~p"/sign-in/challenge")

      assert %{"allowCredentials" => [], "rpId" => "localhost", "userVerification" => "required"} =
               options

      assert byte_size(Base.url_decode64!(options["challenge"], padding: false)) == 32
    end

    test "refuses an answer for another site", %{conn: conn} do
      {_user, authenticator} = registered_passkey()
      conn = sign_in_with(conn, %{authenticator | origin: "https://elsewhere.example"})

      assert json_response(conn, 422)["error"] =~ "did not sign you in"
      refute get_session(conn, :user_id)
    end

    test "refuses an unknown passkey", %{conn: conn} do
      registered_passkey()
      conn = sign_in_with(conn, VirtualAuthenticator.new())
      assert json_response(conn, 422)
    end

    test "refuses a passkey signed by another key", %{conn: conn} do
      {_user, authenticator} = registered_passkey()
      other = VirtualAuthenticator.new()

      forged = %{
        other
        | credential_id: authenticator.credential_id,
          user_handle: authenticator.user_handle
      }

      assert conn |> sign_in_with(forged) |> json_response(422)
    end

    test "refuses an answer without a challenge", %{conn: conn} do
      {_user, authenticator} = registered_passkey()

      options = %{
        "challenge" => Base.url_encode64("guess", padding: false),
        "rpId" => "localhost"
      }

      conn = post(conn, ~p"/sign-in", VirtualAuthenticator.sign_in(authenticator, options))
      assert json_response(conn, 422)
    end

    test "refuses a signature counter that went back", %{conn: conn} do
      {_user, authenticator} = registered_passkey()

      assert build_conn() |> sign_in_with(authenticator, sign_count: 7) |> json_response(200)
      assert conn |> sign_in_with(authenticator, sign_count: 3) |> json_response(422)
    end

    test "sends a signed-in administrator on", %{conn: conn} do
      assert conn |> sign_in() |> get(~p"/sign-in") |> redirected_to() == ~p"/terms"
    end
  end

  test "signing out ends the sign-in and keeps the language", %{conn: conn} do
    conn = conn |> sign_in() |> delete(~p"/sign-out")

    assert redirected_to(conn) == ~p"/sign-in"
    refute get_session(conn, :user_id)
    assert get_session(conn, "locale") == "en"
    assert conn |> get(~p"/sign-in") |> html_response(200) =~ "You have signed out."
    assert conn |> get(~p"/terms") |> redirected_to() == ~p"/sign-in"
  end
end
