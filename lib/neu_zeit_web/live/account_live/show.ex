defmodule NeuZeitWeb.AccountLive.Show do
  @moduledoc """
  The administrator's address and passkeys. Changing passkeys needs a recent
  sign-in.
  """
  use NeuZeitWeb, :live_view

  alias NeuZeit.Accounts
  alias NeuZeitWeb.{Nav, SignInHTML}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Account"))
     |> assign(:recent, Accounts.recent_sign_in?(socket.assigns.current_user))
     |> assign(:deleting, nil)
     |> load()}
  end

  @impl true
  def handle_event("delete_prompt", %{"id" => id}, socket),
    do: {:noreply, assign(socket, :deleting, Enum.find(socket.assigns.passkeys, &(&1.id == id)))}

  def handle_event("delete_cancel", _params, socket),
    do: {:noreply, assign(socket, :deleting, nil)}

  def handle_event("delete_confirm", _params, %{assigns: %{deleting: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("delete_confirm", _params, socket) do
    user = socket.assigns.current_user

    # The page disables deletion without a recent sign-in. This catches a page
    # left open past the limit.
    socket =
      cond do
        not Accounts.recent_sign_in?(user) ->
          socket
          |> assign(:recent, false)
          |> put_flash(:error, gettext("Sign in again to change passkeys."))

        Accounts.delete_passkey(user, socket.assigns.deleting.id) == :ok ->
          put_flash(socket, :info, gettext("Passkey deleted. It no longer signs in."))

        true ->
          socket
      end

    {:noreply, socket |> assign(:deleting, nil) |> load()}
  end

  defp load(socket),
    do: assign(socket, :passkeys, Accounts.list_passkeys(socket.assigns.current_user))

  defp passkey_label(passkey), do: passkey.label || gettext("Passkey")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      nav={Nav.sections(@navigation_term)}
      current_path={~p"/account"}
      terms={@navigation_terms}
      current_term={@navigation_term}
    >
      <.page_header title={gettext("Account")} />
      <SignInHTML.recent_sign_in_notice :if={!@recent} return_to={~p"/account"} />
      <p class="mb-4">
        {gettext("You are signed in as %{email}. Sign-in links go to this address.",
          email: @current_user.email
        )}
      </p>

      <.card title={gettext("Passkeys")}>
        <p class="mb-4">
          {gettext(
            "A passkey signs in without a letter. Add one on each device you use. A deleted passkey stops working at once; a sign-in link still works."
          )}
        </p>

        <.empty_state
          :if={@passkeys == []}
          title={gettext("No passkeys yet")}
          message={gettext("Add a passkey to sign in without a letter.")}
          icon="hero-finger-print"
        />

        <.table :if={@passkeys != []} id="passkeys" rows={@passkeys} row_id={&"passkey-#{&1.id}"}>
          <:col :let={passkey} label={gettext("Name")}>{passkey_label(passkey)}</:col>
          <:col :let={passkey} label={gettext("Added")}>
            <.date value={passkey.inserted_at} format="moment" />
          </:col>
          <:col :let={passkey} label={gettext("Last used")}>
            <.date value={passkey.last_used_at} format="moment" />
          </:col>
          <:action :let={passkey}>
            <button
              class="btn btn-ghost text-error"
              phx-click="delete_prompt"
              phx-value-id={passkey.id}
              disabled={!@recent}
            >
              {gettext("Delete")}
            </button>
          </:action>
        </.table>

        <div class="mt-4 flex flex-wrap items-end gap-2">
          <div class="w-64">
            <.input
              type="text"
              name="label"
              id="passkey-label"
              value=""
              label={gettext("Name of the new passkey")}
              placeholder="MacBook"
              maxlength="100"
            />
          </div>
          <div>
            <SignInHTML.passkey_button
              id="passkey-register"
              ceremony="register"
              challenge_url={~p"/account/passkeys/challenge"}
              response_url={~p"/account/passkeys"}
              label_input="passkey-label"
              class="btn btn-primary"
              disabled={!@recent}
            >
              {gettext("Add a passkey")}
            </SignInHTML.passkey_button>
          </div>
        </div>
      </.card>

      <.alert_dialog
        :if={@deleting}
        title={gettext("Delete %{name}?", name: passkey_label(@deleting))}
        message={
          gettext("The passkey %{name} stops signing in. This cannot be undone.",
            name: passkey_label(@deleting)
          )
        }
        confirm_label={gettext("Delete")}
        on_confirm="delete_confirm"
        on_cancel="delete_cancel"
      />
    </Layouts.app>
    """
  end
end
