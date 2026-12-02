defmodule NeuZeit.Mailer do
  @moduledoc """
  Sends letters through Swoosh: the local mailbox at `/dev/mailbox` in
  development, SMTP from the environment in production.
  """
  use Swoosh.Mailer, otp_app: :neu_zeit
end
