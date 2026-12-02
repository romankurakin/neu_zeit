defmodule NeuZeitWeb.InviteHTML do
  use NeuZeitWeb, :html

  import NeuZeitWeb.SignInHTML, only: [passkey_button: 1]

  def show(assigns) do
    ~H"""
    <Layouts.focus flash={@flash} current_path={~p"/invites/#{@token}"}>
      <h1 class="type-title">{gettext("Create a passkey")}</h1>
      <p>
        {gettext(
          "Invitation for %{name}. Create a passkey to sign in to NeuZeit without a password.",
          name: @user.name
        )}
      </p>
      <p class="type-detail">
        {gettext(
          "The device asks for your fingerprint, face or PIN and keeps the passkey. The link then stops working."
        )}
      </p>
      <.passkey_button
        id="passkey-register"
        ceremony="register"
        challenge_url={~p"/invites/#{@token}/challenge"}
        response_url={~p"/invites/#{@token}"}
      >
        {gettext("Create a passkey")}
      </.passkey_button>
    </Layouts.focus>
    """
  end

  def invalid(assigns) do
    ~H"""
    <Layouts.focus flash={@flash} current_path={~p"/sign-in"}>
      <h1 class="type-title">{gettext("Invitation link")}</h1>
      <p>{NeuZeitWeb.InviteController.invalid_link_message()}</p>
      <.link navigate={~p"/sign-in"} class="btn">{gettext("Sign in")}</.link>
    </Layouts.focus>
    """
  end
end
