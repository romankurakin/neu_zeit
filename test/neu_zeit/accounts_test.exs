defmodule NeuZeit.AccountsTest do
  use NeuZeit.DataCase, async: true

  import ExUnit.CaptureIO

  alias NeuZeit.Accounts
  alias NeuZeit.Accounts.User

  @credential %{credential_id: "credential-1", public_key: %{1 => 2, 3 => -7}, sign_count: 0}

  defp passkey_count(user), do: length(Repo.preload(user, :passkeys, force: true).passkeys)

  describe "invitations" do
    test "create the account and work once" do
      assert {:ok, user, token} = Accounts.invite("  Anna  ")
      assert user.name == "Anna"
      assert Accounts.get_user_by_invite(token).id == user.id
      assert Repo.get!(User, user.id).invite_token_hash == :crypto.hash(:sha256, token)

      assert {:ok, %User{id: id}} = Accounts.accept_invite(token, @credential)
      assert id == user.id
      assert Accounts.get_user_by_invite(token) == nil

      assert Accounts.accept_invite(token, %{@credential | credential_id: "credential-2"}) ==
               {:error, :invalid_invite}

      assert passkey_count(user) == 1
    end

    test "for the same name keep the account and add a passkey" do
      {:ok, user, first} = Accounts.invite("Anna")
      {:ok, _user} = Accounts.accept_invite(first, @credential)

      {:ok, same, second} = Accounts.invite("anna")
      {:ok, _same, third} = Accounts.invite("ANNA ")
      assert same.id == user.id
      assert Repo.aggregate(User, :count) == 1

      # The newest link replaces the earlier one.
      assert Accounts.get_user_by_invite(second) == nil
      assert {:ok, _user} = Accounts.accept_invite(third, %{@credential | credential_id: "c-2"})
      assert passkey_count(user) == 2
    end

    test "stop working after seven days" do
      {:ok, user, token} = Accounts.invite("Anna")
      assert DateTime.diff(user.invite_expires_at, DateTime.utc_now(), :day) in 6..7

      user
      |> Ecto.Changeset.change(invite_expires_at: DateTime.add(DateTime.utc_now(:second), -1))
      |> Repo.update!()

      assert Accounts.get_user_by_invite(token) == nil
      assert Accounts.accept_invite(token, @credential) == {:error, :invalid_invite}
    end

    test "need a name" do
      assert {:error, changeset} = Accounts.invite("   ")
      assert "can't be blank" in errors_on(changeset).name
    end

    test "are printed by bin/invite with the configured host" do
      output = capture_io(fn -> assert NeuZeit.Release.invite("Anna") =~ "/invites/" end)

      assert output =~ "Invitation for Anna."
      assert output =~ NeuZeitWeb.Endpoint.url() <> "/invites/"
    end
  end

  test "a signature counter that does not grow is refused" do
    {:ok, _user, token} = Accounts.invite("Anna")
    {:ok, _user} = Accounts.accept_invite(token, @credential)
    passkey = Accounts.get_passkey_by_credential_id("credential-1")

    # Synced passkeys always report 0.
    assert {:ok, passkey} = Accounts.record_passkey_use(passkey, 0)
    assert {:ok, passkey} = Accounts.record_passkey_use(passkey, 5)
    assert passkey.last_used_at
    assert Accounts.record_passkey_use(passkey, 5) == {:error, :sign_count}
  end
end
