defmodule Pinchflat.Repo.Migrations.CreateFailedLookups do
  use Ecto.Migration

  def change do
    # Videos Fast Indexing couldn't look up (a premiere, blocked in this country), and when to
    # try again. Without it, it asked YouTube about the same ones every 10 minutes.
    create table(:failed_lookups) do
      add :source_id, references(:sources, on_delete: :delete_all), null: false
      add :media_id, :string, null: false
      add :reason, :text
      add :attempts, :integer, null: false, default: 1
      add :retry_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:failed_lookups, [:source_id, :media_id])
  end
end
