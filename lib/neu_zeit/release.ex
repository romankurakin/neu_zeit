defmodule NeuZeit.Release do
  @moduledoc """
  Runs database release tasks without Mix installed.
  """
  @app :neu_zeit

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Prints a sign-in link for the administrator in `ADMIN_EMAIL` and returns it.
  `bin/sign-in-link` calls this when no letter can be sent.

  Creates the account on first use. The link works once, for 15 minutes.
  """
  def sign_in_link do
    load_app()
    [repo | _rest] = repos()

    {:ok, result, _apps} =
      Ecto.Migrator.with_repo(repo, fn _repo ->
        with %NeuZeit.Accounts.User{} = user <- NeuZeit.Accounts.get_or_create_admin() do
          {user, NeuZeit.Accounts.create_login_token(user)}
        end
      end)

    {user, token} =
      result || raise ArgumentError, "set ADMIN_EMAIL to the administrator's address"

    url = sign_in_url(token)

    IO.puts("""
    Sign-in link for #{user.email}. It works once, for #{NeuZeit.Accounts.login_validity_minutes()} minutes:
    #{url}\
    """)

    url
  end

  # The endpoint does not run during release commands, so the URL comes from
  # its configuration.
  defp sign_in_url(token) do
    endpoint = Application.get_env(@app, NeuZeitWeb.Endpoint, [])
    url = Keyword.get(endpoint, :url, [])

    URI.to_string(%URI{
      scheme: Keyword.get(url, :scheme, "http"),
      host: Keyword.get(url, :host, "localhost"),
      port: Keyword.get(url, :port) || get_in(endpoint, [:http, :port]),
      path: "/sign-in/link/" <> token
    })
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
