defmodule NeuZeit.Accounts.UserNotifier do
  @moduledoc """
  Letters to the administrator. The text follows the interface language of
  the request that asked for it.
  """
  use Gettext, backend: NeuZeitWeb.Gettext

  import Swoosh.Email

  require Logger

  alias NeuZeit.Mailer

  @doc "Sends the sign-in link. A failure is logged without the link."
  def deliver_login_link(user, url) do
    email =
      new()
      |> to(user.email)
      |> from({"NeuZeit", sender()})
      |> subject(gettext("Sign in to NeuZeit"))
      |> text_body(
        gettext(
          """
          Open this link to sign in to NeuZeit:

          %{url}

          The link works once, for %{minutes} minutes. If you did not ask for it, ignore this letter.
          """,
          url: url,
          minutes: NeuZeit.Accounts.login_validity_minutes()
        )
      )

    case Mailer.deliver(email) do
      {:ok, _metadata} ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "Sign-in letter not sent: #{inspect(reason)}. bin/sign-in-link prints a link on the server."
        )

        {:error, reason}
    end
  end

  defp sender, do: Application.get_env(:neu_zeit, :mail_from) || "neuzeit@localhost"
end
