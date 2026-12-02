defmodule NeuZeitWeb.AuthTest do
  use NeuZeitWeb.ConnCase, async: true

  import NeuZeit.Fixtures, only: [admin_fixture: 0, user_fixture: 0]
  import NeuZeitWeb.ProblemAssertions

  alias NeuZeit.Accounts.UserToken
  alias NeuZeit.Repo
  alias NeuZeitWeb.Auth

  @moduletag :signed_out

  describe "pages" do
    test "ask a visitor to sign in and remember the page", %{conn: conn} do
      conn = get(conn, ~p"/terms/new")

      assert redirected_to(conn) == ~p"/sign-in"
      assert get_session(conn, :user_return_to) == "/terms/new"
    end

    test "send a LiveView visitor to the sign-in page", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, ~p"/rooms")
    end

    test "open for a signed-in administrator", %{conn: conn} do
      assert {:ok, _view, html} = conn |> sign_in() |> live(~p"/rooms")
      assert html =~ "Sign out"
    end

    test "close after 14 days", %{conn: conn} do
      conn = sign_in(conn)
      fifteen_days_ago = DateTime.utc_now(:second) |> DateTime.shift(day: -15)
      Repo.update_all(UserToken, set: [inserted_at: fifteen_days_ago])

      assert conn |> get(~p"/rooms") |> redirected_to() == ~p"/sign-in"
    end

    test "close for a deleted account", %{conn: conn} do
      admin = admin_fixture()
      conn = sign_in(conn, admin)
      Repo.delete!(admin)

      assert conn |> get(~p"/rooms") |> redirected_to() == ~p"/sign-in"
    end

    test "close for an address that is no longer ADMIN_EMAIL", %{conn: conn} do
      assert conn |> sign_in(user_fixture()) |> get(~p"/rooms") |> redirected_to() ==
               ~p"/sign-in"
    end

    test "check the account again when a LiveView connects" do
      assert {:halt, socket} =
               Auth.on_mount(:require_user, %{}, %{}, %Phoenix.LiveView.Socket{})

      assert {:redirect, %{to: "/sign-in"}} = socket.redirected

      admin = admin_fixture()
      session = %{"user_token" => NeuZeit.Accounts.create_session_token(admin)}

      assert {:cont, socket} =
               Auth.on_mount(:require_user, %{}, session, %Phoenix.LiveView.Socket{})

      assert socket.assigns.current_user.id == admin.id
    end

    test "stay open where a visitor needs them", %{conn: conn} do
      assert conn |> get(~p"/sign-in") |> html_response(200) =~ "Sign in with a passkey"
      assert conn |> get(~p"/health") |> json_response(200)
    end
  end

  describe "the API" do
    test "asks for the token", %{conn: conn} do
      conn = get(conn, ~p"/api/courses")

      response =
        assert_problem(conn, 401, :unauthorized, "Unauthorized", %{"instance" => "/api/courses"})

      assert response["detail"] =~ "Authorization header"
      assert get_resp_header(conn, "www-authenticate") == [~s(Bearer realm="NeuZeit")]
    end

    test "refuses a wrong token", %{conn: conn} do
      conn =
        conn |> put_req_header("authorization", "Bearer wrong") |> post(~p"/api/courses", %{})

      assert_problem(conn, 401, :unauthorized, "Unauthorized")

      assert get_resp_header(conn, "www-authenticate") == [
               ~s(Bearer realm="NeuZeit", error="invalid_token")
             ]
    end

    test "refuses a browser session without the token", %{conn: conn} do
      conn = conn |> sign_in() |> delete_req_header("authorization") |> get(~p"/api/courses")
      assert_problem(conn, 401, :unauthorized, "Unauthorized")
    end

    test "answers 401 before 404 for an unknown path", %{conn: conn} do
      assert_problem(get(conn, "/api/nowhere"), 401, :unauthorized, "Unauthorized")
    end

    test "accepts the token with any letter case of the scheme" do
      conn =
        build_conn()
        |> put_req_header(
          "authorization",
          "bearer " <> Application.fetch_env!(:neu_zeit, :api_token)
        )
        |> get(~p"/api/courses")

      assert json_response(conn, 200)["data"] == []
    end
  end
end
