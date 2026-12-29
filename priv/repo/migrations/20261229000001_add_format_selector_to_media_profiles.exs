defmodule Pinchflat.Repo.Migrations.AddFormatSelectorToMediaProfiles do
  use Ecto.Migration

  def change do
    alter table(:media_profiles) do
      add :format_selector, :text
    end
  end
end
