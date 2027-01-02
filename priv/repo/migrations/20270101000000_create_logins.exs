defmodule Homeyard.Repo.Migrations.CreateLogins do
  use Ecto.Migration

  def change do
    create table(:logins, primary_key: false) do
      add :id, :string, primary_key: true
      add :used_at, :utc_datetime, null: false
    end
  end
end
