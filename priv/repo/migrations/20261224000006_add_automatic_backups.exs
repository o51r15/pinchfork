defmodule Pinchflat.Repo.Migrations.AddAutomaticBackups do
  use Ecto.Migration

  def change do
    alter table(:settings) do
      add :automatic_backups, :boolean, null: false, default: true
    end
  end
end
