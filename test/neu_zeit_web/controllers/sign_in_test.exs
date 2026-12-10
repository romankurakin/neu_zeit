defmodule NeuZeitWeb.SignInTest do
  use NeuZeitWeb.ConnCase, async: true

  import NeuZeit.Fixtures, only: [admin_fixture: 0, user_fixture: 0]

  alias NeuZeit.Accounts
  alias NeuZeitWeb.VirtualAuthenticator

  @moduletag :signed_out

  setup %{conn: conn} do
    {:ok, conn: unique_client_conn(conn)}
  end

  # Give each async test its own client IP so sign-in tests do not share one
  # rate-limit bucket on 127.0.0.1.
  defp unique_client_conn(conn \\ build_conn()) do
    n = :erlang.unique_integer([:positive])
    %{conn | remote_ip: {198, 51, 100 + div(rem(n, 65_024), 254), rem(n, 254) + 1}}
  end

  defp sent_link_token do
    assert_received {:email, email}
    assert [_, token] = Regex.run(~r{/sign-in/link/([\w-]+)}, email.text_body)
    token
  end

  defp sign_in_with(conn, authenticator, opts \\ []) do
    conn = post(conn, ~p"/sign-in/challenge", %{})
    options = json_response(conn, 200)
    post(conn, ~p"/sign-in/passkey", VirtualAuthenticator.sign_in(authenticator, options, opts))
  end

  defp registered_passkey(user \\ admin_fixture()) do
    {conn, authenticator} = build_conn() |> sign_in(user) |> add_passkey()
    assert json_response(conn, 200) == %{"redirect" => "/account"}
    authenticator
  end

  describe "a sign-in link" do
    test "goes to ADMIN_EMAIL, signs in once and stops working", %{conn: conn} do
      conn = post(conn, ~p"/sign-in/link", %{"email" => "admin@example.com"})
      assert redirected_to(conn) == ~p"/sign-in"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "If this address may sign in"

      token = sent_link_token()

      # Opening the link only shows a button, so a mail scanner cannot use it.
      for _visit <- 1..2 do
        assert build_conn() |> get(~p"/sign-in/link/#{token}") |> html_response(200) =~
                 "Sign in as admin@example.com?"
      end

      conn = post(build_conn(), ~p"/sign-in/link/#{token}")
      assert redirected_to(conn) == ~p"/terms"
      assert Accounts.get_user_by_session_token(get_session(conn, :user_token))
      assert conn |> get(~p"/terms") |> html_response(200) =~ "Terms"

      assert build_conn() |> post(~p"/sign-in/link/#{token}") |> html_response(404) =~
               "already used or has expired"
    end

    test "answers the same for any address and sends nothing", %{conn: conn} do
      conn = post(conn, ~p"/sign-in/link", %{"email" => "someone@example.com"})

      assert redirected_to(conn) == ~p"/sign-in"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "If this address may sign in"
      refute_received {:email, _email}
    end

    test "points at the configured host", %{conn: conn} do
      post(conn, ~p"/sign-in/link", %{"email" => "admin@example.com"})
      assert_received {:email, email}
      assert email.text_body =~ NeuZeitWeb.Endpoint.url() <> "/sign-in/link/"
    end

    @tag locale: "ru"
    test "comes in the interface language", %{conn: conn} do
      post(conn, ~p"/sign-in/link", %{"email" => "admin@example.com"})
      assert_received {:email, email}
      assert email.subject == "Вход в NeuZeit"
    end

    test "returns to the page first asked for", %{conn: conn} do
      conn = get(conn, ~p"/terms/new")
      assert redirected_to(conn) == ~p"/sign-in"

      token = Accounts.create_login_token(admin_fixture())
      assert conn |> post(~p"/sign-in/link/#{token}") |> redirected_to() == "/terms/new"
    end

    test "that is unknown shows how to get a new one", %{conn: conn} do
      assert conn |> get(~p"/sign-in/link/unknown") |> html_response(404) =~ "Ask for a new one"
    end
  end

  describe "a passkey" do
    test "signs in and returns to the page first asked for", %{conn: conn} do
      authenticator = registered_passkey()

      conn = get(conn, ~p"/terms/new")
      conn = sign_in_with(conn, authenticator)
      assert json_response(conn, 200) == %{"redirect" => "/terms/new"}
      assert conn |> get(~p"/terms") |> html_response(200) =~ "Terms"
    end

    test "is offered by the device without a typed name", %{conn: conn} do
      conn = post(conn, ~p"/sign-in/challenge", %{})

      assert %{"allowCredentials" => [], "rpId" => "localhost", "userVerification" => "required"} =
               options = json_response(conn, 200)

      assert byte_size(Base.url_decode64!(options["challenge"], padding: false)) == 32
    end

    test "is refused for another site", %{conn: conn} do
      authenticator = registered_passkey()
      conn = sign_in_with(conn, %{authenticator | origin: "https://elsewhere.example"})

      assert json_response(conn, 422)["error"] =~ "did not sign you in"
      refute get_session(conn, :user_token)
    end

    test "is refused when unknown or signed by another key", %{conn: conn} do
      authenticator = registered_passkey()
      forged = %{VirtualAuthenticator.new() | credential_id: authenticator.credential_id}

      assert conn |> sign_in_with(VirtualAuthenticator.new()) |> json_response(422)
      assert unique_client_conn() |> sign_in_with(forged) |> json_response(422)
    end

    test "is refused without a challenge", %{conn: conn} do
      authenticator = registered_passkey()

      options = %{
        "challenge" => Base.url_encode64("guess", padding: false),
        "rpId" => "localhost"
      }

      conn =
        post(conn, ~p"/sign-in/passkey", VirtualAuthenticator.sign_in(authenticator, options))

      assert json_response(conn, 422)
    end

    test "is refused when its counter went back", %{conn: conn} do
      authenticator = registered_passkey()

      assert unique_client_conn()
             |> sign_in_with(authenticator, sign_count: 7)
             |> json_response(200)

      assert conn |> sign_in_with(authenticator, sign_count: 3) |> json_response(422)
    end

    test "of an added administrator works until the account is removed", %{conn: conn} do
      added = user_fixture()
      authenticator = registered_passkey(added)
      assert unique_client_conn() |> sign_in_with(authenticator) |> json_response(200)

      {:ok, _hashes} = Accounts.remove_admin(admin_fixture(), added)
      assert conn |> sign_in_with(authenticator) |> json_response(422)
    end
  end

  test "a signed-in administrator skips the sign-in page", %{conn: conn} do
    assert conn |> sign_in() |> get(~p"/sign-in") |> redirected_to() == ~p"/terms"
  end

  test "signing in again confirms a change and returns to its page", %{conn: conn} do
    admin = admin_fixture()
    conn = sign_in(conn, admin)
    old_token = get_session(conn, :user_token)

    html = conn |> get(~p"/sign-in?#{[return_to: "/administrators"]}") |> html_response(200)
    assert html =~ "Sign in again to confirm a change"
    assert html =~ ~s(value="admin@example.com")

    conn = get(conn, ~p"/sign-in?#{[return_to: "/administrators"]}")
    conn = post(conn, ~p"/sign-in/link/#{Accounts.create_login_token(admin)}")

    assert redirected_to(conn) == "/administrators"
    assert Accounts.get_user_by_session_token(old_token) == nil

    assert Accounts.recent_sign_in?(
             Accounts.get_user_by_session_token(get_session(conn, :user_token))
           )
  end

  test "asking for a link while signing in again stays on the sign-in page", %{conn: conn} do
    conn = conn |> sign_in() |> get(~p"/sign-in?#{[return_to: "/administrators"]}")
    conn = post(conn, ~p"/sign-in/link", %{"email" => "admin@example.com"})

    assert redirected_to(conn) == "/sign-in?return_to=%2Fadministrators"
    assert_received {:email, _email}
  end

  test "a return path off the site is ignored", %{conn: conn} do
    conn = get(conn, ~p"/sign-in?#{[return_to: "//elsewhere.example/"]}")

    assert html_response(conn, 200)
    refute get_session(conn, :user_return_to)
  end

  test "signing out ends this sign-in and keeps the language", %{conn: conn} do
    conn = sign_in(conn)
    token = get_session(conn, :user_token)
    conn = delete(conn, ~p"/sign-out")

    assert redirected_to(conn) == ~p"/sign-in"
    assert Accounts.get_user_by_session_token(token) == nil
    refute get_session(conn, :user_token)
    assert get_session(conn, "locale") == "en"
    assert conn |> get(~p"/sign-in") |> html_response(200) =~ "You have signed out."
    assert conn |> get(~p"/terms") |> redirected_to() == ~p"/sign-in"
  end
end
