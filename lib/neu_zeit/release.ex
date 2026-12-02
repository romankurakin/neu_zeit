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
  Prints an invitation link for the administrator named in `INVITE_NAME`.
  `bin/invite NAME` calls this.
  """
  def invite, do: invite(System.fetch_env!("INVITE_NAME"))

  @doc """
  Prints an invitation link for the named administrator and returns it.

  Creates the account if it does not exist. For an existing account the link
  adds another passkey and replaces any earlier link.
  """
  def invite(name) do
    load_app()
    [repo | _rest] = repos()

    {:ok, result, _apps} =
      Ecto.Migrator.with_repo(repo, fn _repo -> NeuZeit.Accounts.invite(name) end)

    case result do
      {:ok, user, token} ->
        url = invite_url(token)

        IO.puts("""
        Invitation for #{user.name}. It creates a passkey once, until #{user.invite_expires_at}:
        #{url}\
        """)

        url

      {:error, changeset} ->
        raise ArgumentError, "invalid name: #{inspect(changeset.errors)}"
    end
  end

  # The endpoint does not run during release commands, so the URL comes from
  # its configuration.
  defp invite_url(token) do
    endpoint = Application.get_env(@app, NeuZeitWeb.Endpoint, [])
    url = Keyword.get(endpoint, :url, [])

    URI.to_string(%URI{
      scheme: Keyword.get(url, :scheme, "http"),
      host: Keyword.get(url, :host, "localhost"),
      port: Keyword.get(url, :port) || get_in(endpoint, [:http, :port]),
      path: "/invites/" <> token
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
