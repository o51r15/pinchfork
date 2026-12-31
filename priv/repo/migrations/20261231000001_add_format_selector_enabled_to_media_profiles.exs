defmodule Pinchflat.Repo.Migrations.AddFormatSelectorEnabledToMediaProfiles do
  use Ecto.Migration

  def up do
    alter table(:media_profiles) do
      add :format_selector_enabled, :boolean, null: false, default: false
    end

    # Before there was a switch, having a custom format meant using it
    execute(
      "UPDATE media_profiles SET format_selector_enabled = true WHERE format_selector IS NOT NULL"
    )
  end

  def down do
    alter table(:media_profiles) do
      remove :format_selector_enabled
    end
  end
end
