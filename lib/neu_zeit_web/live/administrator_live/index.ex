defmodule NeuZeitWeb.AdministratorLive.Index do
  @moduledoc """
  The addresses that may sign in. Adding or removing one needs a recent
  sign-in. The `ADMIN_EMAIL` account and the administrator's own account
  cannot be removed here.
  """
  use NeuZeitWeb, :live_view

  alias NeuZeit.Accounts
  alias NeuZeitWeb.{Auth, Nav, SignInHTML}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Administrators"))
     |> assign(:recent, Accounts.recent_sign_in?(socket.assigns.current_user))
     |> assign(:removing, nil)
     |> assign(:added, 0)
     |> assign(:form, to_form(Accounts.change_admin(), as: :admin))
     |> load()}
  end

  @impl true
  def handle_event("add", %{"admin" => attrs}, socket) do
    with :ok <- require_recent(socket),
         {:ok, admin} <- Accounts.add_admin(attrs) do
      {:noreply,
       socket
       |> put_flash(
         :info,
         gettext(
           "%{email} may now sign in: a sign-in link comes on request from the sign-in page.",
           email: admin.email
         )
       )
       |> assign(:form, to_form(Accounts.change_admin(), as: :admin))
       |> update(:added, &(&1 + 1))
       |> load()}
    else
      {:error, :not_recent} ->
        {:noreply, not_recent(socket)}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, as: :admin, action: :insert))}
    end
  end

  def handle_event("remove_prompt", %{"id" => id}, socket) do
    removing =
      Enum.find_value(socket.assigns.admins, fn {admin, _count} -> admin.id == id && admin end)

    {:noreply, assign(socket, :removing, removing)}
  end

  def handle_event("remove_cancel", _params, socket),
    do: {:noreply, assign(socket, :removing, nil)}

  def handle_event("remove_confirm", _params, %{assigns: %{removing: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("remove_confirm", _params, socket) do
    removing = socket.assigns.removing

    socket =
      with :ok <- require_recent(socket),
           {:ok, session_hashes} <- Accounts.remove_admin(socket.assigns.current_user, removing) do
        Auth.disconnect_sessions(session_hashes)

        put_flash(
          socket,
          :info,
          gettext("%{email} can no longer sign in.", email: removing.email)
        )
      else
        {:error, :not_recent} -> not_recent(socket)
        {:error, _reason} -> put_flash(socket, :error, gettext("This administrator stays."))
      end

    {:noreply, socket |> assign(:removing, nil) |> load()}
  end

  defp load(socket), do: assign(socket, :admins, Accounts.list_admins())

  # The page disables changes without a recent sign-in. This catches a page
  # left open past the limit.
  defp require_recent(socket) do
    if Accounts.recent_sign_in?(socket.assigns.current_user), do: :ok, else: {:error, :not_recent}
  end

  defp not_recent(socket) do
    socket
    |> assign(:recent, false)
    |> put_flash(:error, gettext("Sign in again to change administrators."))
  end

  # Names why an administrator cannot be removed here, or nil.
  defp kept_reason(admin, current_user) do
    cond do
      admin.id == current_user.id ->
        gettext("You cannot remove your own account.")

      Accounts.configured_admin?(admin) ->
        gettext("ADMIN_EMAIL on the server names this address.")

      true ->
        nil
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      nav={Nav.sections(@navigation_term)}
      current_path={~p"/administrators"}
      terms={@navigation_terms}
      current_term={@navigation_term}
    >
      <.page_header title={gettext("Administrators")} />
      <SignInHTML.recent_sign_in_notice :if={!@recent} return_to={~p"/administrators"} />
      <p class="mb-4">
        {gettext(
          "Every administrator may change all data. An added address signs in with a link that its owner asks for on the sign-in page."
        )}
      </p>

      <.table
        id="administrators"
        rows={@admins}
        row_id={fn {admin, _count} -> "admin-#{admin.id}" end}
      >
        <:col :let={{admin, _count}} label={gettext("Email")}>
          {admin.email}
          <span :if={admin.id == @current_user.id} class="badge badge-ghost ml-2">
            {gettext("you")}
          </span>
        </:col>
        <:col :let={{_admin, count}} label={gettext("Passkeys")} numeric>{count}</:col>
        <:col :let={{admin, _count}} label={gettext("Added")}>
          <.date value={admin.inserted_at} format="date" />
        </:col>
        <:action :let={{admin, _count}}>
          <button
            class="btn btn-ghost text-error"
            phx-click="remove_prompt"
            phx-value-id={admin.id}
            disabled={!@recent or kept_reason(admin, @current_user) != nil}
            title={kept_reason(admin, @current_user)}
          >
            {gettext("Remove")}
          </button>
        </:action>
      </.table>

      <.form
        for={@form}
        id="add-administrator-form"
        phx-submit="add"
        class="mt-4 flex flex-wrap items-end gap-2"
      >
        <div class="w-72">
          <%!-- A new ID after each address replaces the field, which empties it. --%>
          <.input
            field={@form[:email]}
            id={"admin-email-#{@added}"}
            type="email"
            label={gettext("Address of a new administrator")}
            autocomplete="off"
            required
          />
        </div>
        <.button variant="primary" disabled={!@recent} phx-disable-with={gettext("Adding")}>
          {gettext("Add")}
        </.button>
      </.form>

      <.alert_dialog
        :if={@removing}
        title={gettext("Remove %{email}?", email: @removing.email)}
        message={
          gettext(
            "%{email} stops signing in at once; its passkeys and sign-ins are deleted. This cannot be undone.",
            email: @removing.email
          )
        }
        confirm_label={gettext("Remove")}
        on_confirm="remove_confirm"
        on_cancel="remove_cancel"
      />
    </Layouts.app>
    """
  end
end
