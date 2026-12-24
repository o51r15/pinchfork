defmodule Pinchflat.Repo.Migrations.RememberMissingFiles do
  use Ecto.Migration

  def change do
    # Where a video's files were when they went missing, so they can be matched up again
    # when they're back (a drive that was offline, a folder that wasn't mounted).
    alter table(:media_items) do
      add :missing_filepaths, :map
    end

    # Pinchfork's own copy of the thumbnail is nice to have. A video without one is still
    # downloaded.
    alter table(:media_metadata) do
      modify :thumbnail_filepath, :string, null: true, from: {:string, null: false}
    end
  end
end
