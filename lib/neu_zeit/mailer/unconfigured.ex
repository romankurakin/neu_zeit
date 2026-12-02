defmodule NeuZeit.Mailer.Unconfigured do
  @moduledoc """
  Refuses every letter when production has no `SMTP_HOST`. A sign-in link
  then never reaches a log; `bin/sign-in-link` prints one on the server.
  """
  use Swoosh.Adapter

  @impl true
  def deliver(_email, _config), do: {:error, :smtp_not_configured}
end
