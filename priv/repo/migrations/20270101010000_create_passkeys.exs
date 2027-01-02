defmodule Homeyard.Repo.Migrations.CreatePasskeys do
  use Ecto.Migration

  def change do
    create table(:passkeys, primary_key: false) do
      add :id, :string, primary_key: true
      add :name, :string, null: false
      add :host, :string, null: false
      add :public_key, :binary, null: false
      add :added_at, :utc_datetime, null: false
      add :used_at, :utc_datetime
    end

    # Those of before were all made with the password
    alter table(:logins) do
      add :passkey_id, :string
    end
  end
end
