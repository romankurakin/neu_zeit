defmodule NeuZeitWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :neu_zeit

  # Session cookies are signed but not encrypted. Their contents can be read.
  # Set `:encryption_salt` to encrypt them.
  # NeuZeitWeb.Auth also checks the sign-in time stored in the cookie.
  @session_options [
    store: :cookie,
    key: "_neu_zeit_key",
    signing_salt: "7y4+3vEJ",
    same_site: "Lax",
    max_age: 14 * 24 * 60 * 60
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: [connect_info: [session: @session_options]]

  # Code reloading is controlled by the endpoint :code_reloader option.
  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket,
      websocket: true,
      longpoll: true

    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
    # Tailwind writes CSS to priv/static; Volt serves JavaScript from source.
    plug Plug.Static,
      at: "/assets/css",
      from: {:neu_zeit, "priv/static/assets/css"},
      gzip: false

    plug Volt.DevServer, root: "assets"
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :neu_zeit
  end

  # Serves priv/static at the root URL. Enables compressed assets when code reloading is off.
  plug Plug.Static,
    at: "/",
    from: :neu_zeit,
    gzip: not code_reloading?,
    only: NeuZeitWeb.static_paths(),
    raise_on_missing_only: code_reloading?

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint], log: {__MODULE__, :log_level, []}

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug NeuZeitWeb.Router

  # Container health checks call /health every few seconds. Keep them out of
  # the request log. A failed check logs its own warning.
  # A sign-in link path holds a token that would sign its reader in.
  @doc false
  def log_level(%{path_info: ["health"]}), do: false
  def log_level(%{path_info: ["sign-in", "link", _token]}), do: false
  def log_level(_conn), do: :info
end
