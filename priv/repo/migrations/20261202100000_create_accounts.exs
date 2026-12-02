defmodule NeuZeit.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  def change do
    create table(:users) do
      add :name, :string, null: false
      add :invite_token_hash, :binary
      add :invite_expires_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:users, ["lower(name)"], name: :users_name_index)
    create unique_index(:users, [:invite_token_hash])

    create table(:passkeys) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :credential_id, :binary, null: false
      add :public_key, :binary, null: false
      add :sign_count, :bigint, null: false, default: 0
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:passkeys, [:credential_id])
    create index(:passkeys, [:user_id])
  end
end
