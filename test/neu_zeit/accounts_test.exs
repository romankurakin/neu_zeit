defmodule NeuZeit.AccountsTest do
  use NeuZeit.DataCase, async: true

  import ExUnit.CaptureIO
  import NeuZeit.Fixtures, only: [admin_fixture: 0, user_fixture: 0]

  alias NeuZeit.Accounts
  alias NeuZeit.Accounts.{User, UserToken}

  @credential %{credential_id: "credential-1", public_key: %{1 => 2, 3 => -7}, sign_count: 0}

  defp link_url(token), do: "https://neuzeit.example/sign-in/link/" <> token

  defp age(context, amount, unit) do
    inserted_at = DateTime.utc_now(:second) |> DateTime.shift([{unit, -amount}])

    Repo.update_all(from(t in UserToken, where: t.context == ^context),
      set: [inserted_at: inserted_at]
    )
  end

  describe "sign-in links" do
    test "go only to ADMIN_EMAIL, without case and spaces" do
      assert Accounts.deliver_login_link("someone@example.com", &link_url/1) == :ok
      refute_received {:email, _email}
      refute Repo.exists?(User)

      assert Accounts.deliver_login_link("  ADMIN@Example.com ", &link_url/1) == :ok
      assert_received {:email, email}
      assert email.to == [{"", "admin@example.com"}]
      assert [_, token] = Regex.run(~r{/sign-in/link/([\w-]+)}, email.text_body)

      # The account appears with the first link; only the token's hash is stored.
      assert %User{email: "admin@example.com"} = Accounts.get_user_by_login_token(token)
      assert Repo.get_by(UserToken, token_hash: :crypto.hash(:sha256, token))
    end

    test "go out at most once a minute" do
      Accounts.deliver_login_link("admin@example.com", &link_url/1)
      Accounts.deliver_login_link("admin@example.com", &link_url/1)

      assert_received {:email, _email}
      refute_received {:email, _email}
    end

    test "work once, and using one ends the others" do
      admin = admin_fixture()
      first = Accounts.create_login_token(admin)
      second = Accounts.create_login_token(admin)

      assert {:ok, %User{id: id}} = Accounts.use_login_token(first)
      assert id == admin.id
      assert Accounts.use_login_token(first) == {:error, :invalid_link}
      assert Accounts.use_login_token(second) == {:error, :invalid_link}
    end

    test "stop working after 15 minutes" do
      token = Accounts.create_login_token(admin_fixture())
      age("login", 16, :minute)

      assert Accounts.get_user_by_login_token(token) == nil
      assert Accounts.use_login_token(token) == {:error, :invalid_link}
    end

    test "are printed by bin/sign-in-link with the configured host" do
      output = capture_io(fn -> send(self(), {:url, NeuZeit.Release.sign_in_link()}) end)
      assert_received {:url, url}

      assert output =~ "Sign-in link for admin@example.com."
      assert String.starts_with?(url, NeuZeitWeb.Endpoint.url() <> "/sign-in/link/")
      assert Accounts.get_user_by_login_token(url |> String.split("/") |> List.last())
    end
  end

  describe "sessions" do
    test "last 14 days or until deleted" do
      admin = admin_fixture()
      token = Accounts.create_session_token(admin)
      assert Accounts.get_user_by_session_token(token).id == admin.id

      Accounts.delete_session_token(token)
      assert Accounts.get_user_by_session_token(token) == nil

      token = Accounts.create_session_token(admin)
      age("session", 15, :day)
      assert Accounts.get_user_by_session_token(token) == nil
    end

    test "end when ADMIN_EMAIL names another address" do
      former = user_fixture()
      token = Accounts.create_session_token(former)

      assert Accounts.get_user_by_session_token(token) == nil
    end
  end

  describe "passkeys" do
    test "any number may be added and every one deleted" do
      admin = admin_fixture()

      for {id, label} <- [{"a", " MacBook "}, {"b", "iPhone"}, {"c", "  "}] do
        assert {:ok, _passkey} =
                 Accounts.add_passkey(admin, %{@credential | credential_id: id}, label)
      end

      passkeys = Accounts.list_passkeys(admin)
      assert Enum.map(passkeys, & &1.label) == ["MacBook", "iPhone", nil]

      for passkey <- passkeys, do: assert(Accounts.delete_passkey(admin, passkey.id) == :ok)
      assert Accounts.list_passkeys(admin) == []
      assert Accounts.delete_passkey(admin, hd(passkeys).id) == {:error, :not_found}
    end

    test "are unique by credential ID" do
      admin = admin_fixture()
      assert {:ok, _passkey} = Accounts.add_passkey(admin, @credential)
      assert {:error, changeset} = Accounts.add_passkey(admin, @credential)
      assert "has already been taken" in errors_on(changeset).credential_id
    end

    test "of an address that is no longer ADMIN_EMAIL are not found" do
      {:ok, _passkey} = Accounts.add_passkey(user_fixture(), @credential)
      assert Accounts.get_passkey_by_credential_id("credential-1") == nil
    end

    test "refuse a signature counter that did not grow" do
      {:ok, _passkey} = Accounts.add_passkey(admin_fixture(), @credential)
      passkey = Accounts.get_passkey_by_credential_id("credential-1")

      # Synced passkeys always report 0.
      assert {:ok, passkey} = Accounts.record_passkey_use(passkey, 0)
      assert {:ok, passkey} = Accounts.record_passkey_use(passkey, 5)
      assert passkey.last_used_at
      assert Accounts.record_passkey_use(passkey, 5) == {:error, :sign_count}
    end
  end
end
