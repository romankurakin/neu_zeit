defmodule NeuZeitWeb.SignInHTML do
  use NeuZeitWeb, :html

  def new(assigns) do
    ~H"""
    <Layouts.focus flash={@flash} current_path={~p"/sign-in"}>
      <h1 class="type-title">{gettext("Sign in")}</h1>
      <p>
        {gettext("Use the passkey saved on this device, on your phone or in your password manager.")}
      </p>
      <.passkey_button
        id="passkey-sign-in"
        ceremony="sign-in"
        challenge_url={~p"/sign-in/challenge"}
        response_url={~p"/sign-in"}
      >
        {gettext("Sign in with a passkey")}
      </.passkey_button>
      <p class="type-detail">
        {gettext("No passkey yet? Open the invitation link from your administrator.")}
      </p>
    </Layouts.focus>
    """
  end

  @doc """
  Renders a button that runs a passkey ceremony in `assets/js/passkey.ts`, and
  the line where the script reports a failure.
  """
  attr :id, :string, required: true
  attr :ceremony, :string, values: ~w(sign-in register), required: true
  attr :challenge_url, :string, required: true
  attr :response_url, :string, required: true
  slot :inner_block, required: true

  def passkey_button(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      class="btn btn-primary w-full"
      aria-describedby={"#{@id}-status"}
      data-passkey={@ceremony}
      data-challenge-url={@challenge_url}
      data-response-url={@response_url}
      data-status={"#{@id}-status"}
      data-cancelled-message={gettext("The passkey request was cancelled or timed out. Try again.")}
      data-unsupported-message={
        gettext("This browser cannot use passkeys. Open the page in a current browser.")
      }
      data-failed-message={gettext("Something went wrong. Reload the page and try again.")}
      data-registered-message={
        gettext("This device already holds a passkey for this account. Sign in with it.")
      }
    >
      <.icon name="hero-finger-print" class="size-5" />
      {render_slot(@inner_block)}
    </button>
    <p id={"#{@id}-status"} role="alert" class="text-error empty:hidden"></p>
    """
  end
end
