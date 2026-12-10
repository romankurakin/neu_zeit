import Config

# Runtime configuration runs after compilation and before startup, including releases.
# Read runtime environment variables here; put compile-time options in config.exs.

# To start the HTTP server in a release:
#
#     PHX_SERVER=true bin/neu_zeit start
if System.get_env("PHX_SERVER") do
  config :neu_zeit, NeuZeitWeb.Endpoint, server: true
end

config :neu_zeit, NeuZeitWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :prod do
  solver_max_memory_mb =
    case System.get_env("SOLVER_MAX_MEMORY_MB") do
      nil -> nil
      "" -> nil
      value -> String.to_integer(value)
    end

  config :neu_zeit,
    solver_workers:
      String.to_integer(
        System.get_env("SOLVER_WORKERS") || "#{min(System.schedulers_online(), 8)}"
      ),
    solver_max_concurrency: String.to_integer(System.get_env("SOLVER_MAX_CONCURRENCY") || "1"),
    solver_max_memory_mb: solver_max_memory_mb

  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :neu_zeit, NeuZeit.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    socket_options: maybe_ipv6

  # Read the production signing secret from the environment.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :neu_zeit, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # Without API_TOKEN the API answers every request with 401. ADMIN_EMAIL names
  # the first administrator, who adds the others in the interface.
  config :neu_zeit,
    api_token: System.get_env("API_TOKEN"),
    admin_email: System.get_env("ADMIN_EMAIL"),
    mail_from: System.get_env("MAIL_FROM") || System.get_env("SMTP_USERNAME"),
    trusted_proxies: System.get_env("TRUSTED_PROXIES")

  # Port 465 opens TLS at once; other ports, usually 587, upgrade with STARTTLS.
  # Without SMTP_HOST no letter is sent; bin/sign-in-link prints a link instead.
  if smtp_host = System.get_env("SMTP_HOST") do
    smtp_port = String.to_integer(System.get_env("SMTP_PORT", "587"))

    tls_options = [
      versions: [:"tlsv1.2", :"tlsv1.3"],
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: String.to_charlist(smtp_host),
      depth: 99,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    tls =
      if smtp_port == 465,
        do: [ssl: true, sockopts: tls_options],
        else: [ssl: false, tls: :always, tls_options: tls_options]

    config :neu_zeit,
           NeuZeit.Mailer,
           [
             adapter: Swoosh.Adapters.SMTP,
             relay: smtp_host,
             port: smtp_port,
             username: System.get_env("SMTP_USERNAME"),
             password: System.get_env("SMTP_PASSWORD"),
             auth: :always,
             retries: 1
           ] ++ tls
  else
    config :neu_zeit, NeuZeit.Mailer, adapter: NeuZeit.Mailer.Unconfigured
  end

  config :neu_zeit, NeuZeitWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Bind HTTP on all IPv6 interfaces. Use {0, 0, 0, 0, 0, 0, 0, 1} for loopback access.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # For endpoint TLS, configure :https with the port, keyfile and certfile.
  # See https://hexdocs.pm/plug/Plug.SSL.html for TLS and redirect options.
end
