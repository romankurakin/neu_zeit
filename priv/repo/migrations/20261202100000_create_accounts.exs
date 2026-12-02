defmodule NeuZeit.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  def change do
    create table(:users) do
      add :email, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:users, [:email])
    create constraint(:users, :users_email_lowercase_ck, check: "email = lower(email)")

    create table(:user_tokens) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :context, :string, null: false
      add :token_hash, :binary, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:user_tokens, [:token_hash])
    create index(:user_tokens, [:user_id, :context])

    create constraint(:user_tokens, :user_tokens_context_ck,
             check: "context IN ('login', 'session')"
           )

    create table(:passkeys) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :credential_id, :binary, null: false
      add :public_key, :binary, null: false
      add :sign_count, :bigint, null: false, default: 0
      add :label, :string
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:passkeys, [:credential_id])
    create index(:passkeys, [:user_id])
  end
end
