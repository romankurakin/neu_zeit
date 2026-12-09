defmodule NeuZeitWeb.SignInHTML do
  use NeuZeitWeb, :html

  def new(assigns) do
    ~H"""
    <Layouts.focus flash={@flash} current_path={~p"/sign-in"}>
      <h1 class="type-title">{gettext("Sign in")}</h1>
      <p :if={@current_user} id="sign-in-again">
        {gettext("Sign in again to confirm a change to administrators or passkeys.")}
      </p>
      <.passkey_button
        id="passkey-sign-in"
        ceremony="sign-in"
        challenge_url={~p"/sign-in/challenge"}
        response_url={~p"/sign-in/passkey"}
      >
        {gettext("Sign in with a passkey")}
      </.passkey_button>
      <div class="divider type-detail">{gettext("or by email")}</div>
      <form
        id="sign-in-link-form"
        action={~p"/sign-in/link"}
        method="post"
        class="flex flex-col gap-3"
      >
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <.input
          type="email"
          name="email"
          id="sign-in-email"
          value={@current_user && @current_user.email}
          label={gettext("Email")}
          autocomplete="email"
          required
        />
        <.button type="submit" class="w-full">{gettext("Send a sign-in link")}</.button>
      </form>
    </Layouts.focus>
    """
  end

  def confirm(assigns) do
    ~H"""
    <Layouts.focus flash={@flash} current_path={~p"/sign-in"}>
      <h1 class="type-title">{gettext("Sign in")}</h1>
      <p>{gettext("Sign in as %{email}?", email: @user.email)}</p>
      <form id="use-sign-in-link-form" action={~p"/sign-in/link/#{@token}"} method="post">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <.button type="submit" variant="primary" class="w-full">
          {pgettext("button", "Sign in")}
        </.button>
      </form>
    </Layouts.focus>
    """
  end

  def invalid_link(assigns) do
    ~H"""
    <Layouts.focus flash={@flash} current_path={~p"/sign-in"}>
      <h1 class="type-title">{gettext("Sign in")}</h1>
      <p>{gettext("This sign-in link was already used or has expired. Ask for a new one.")}</p>
      <.link href={~p"/sign-in"} class="btn">{gettext("Back to sign-in")}</.link>
    </Layouts.focus>
    """
  end

  @doc """
  Tells why the controls of a page are off: changing administrators and
  passkeys needs a recent sign-in. The link signs in again and returns to the
  page.
  """
  attr :return_to, :string, required: true

  def recent_sign_in_notice(assigns) do
    ~H"""
    <div id="recent-sign-in-notice" role="status" class="alert mb-4 flex flex-wrap justify-between">
      <span>
        {gettext(
          "To change anything here, sign in again: the last sign-in was over %{minutes} minutes ago.",
          minutes: NeuZeit.Accounts.recent_sign_in_minutes()
        )}
      </span>
      <.link href={~p"/sign-in?#{[return_to: @return_to]}"} class="btn btn-sm">
        {gettext("Sign in again")}
      </.link>
    </div>
    """
  end

  @doc """
  Renders a button that runs a passkey ceremony in `assets/js/passkey.ts`, and
  the line where the script reports a failure. `label_input` names an input
  whose text becomes the new passkey's label.
  """
  attr :id, :string, required: true
  attr :ceremony, :string, values: ~w(sign-in register), required: true
  attr :challenge_url, :string, required: true
  attr :response_url, :string, required: true
  attr :label_input, :string, default: nil
  attr :class, :any, default: "btn btn-primary w-full"
  attr :disabled, :boolean, default: false
  slot :inner_block, required: true

  def passkey_button(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      class={@class}
      aria-describedby={"#{@id}-status"}
      disabled={@disabled}
      data-passkey={@ceremony}
      data-challenge-url={@challenge_url}
      data-response-url={@response_url}
      data-label-input={@label_input}
      data-status={"#{@id}-status"}
      data-cancelled-message={gettext("The passkey request was cancelled or timed out. Try again.")}
      data-unsupported-message={
        gettext("This browser cannot use passkeys. Open the page in a current browser.")
      }
      data-failed-message={gettext("Something went wrong. Reload the page and try again.")}
      data-registered-message={gettext("This device already holds a passkey for this account.")}
    >
      <.icon name="hero-finger-print" class="size-5" />
      {render_slot(@inner_block)}
    </button>
    <p id={"#{@id}-status"} role="alert" class="text-error empty:hidden"></p>
    """
  end
end
