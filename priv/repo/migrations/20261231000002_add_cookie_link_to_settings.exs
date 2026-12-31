defmodule Pinchflat.Repo.Migrations.AddCookieLinkToSettings do
  use Ecto.Migration

  def change do
    alter table(:settings) do
      add :cookie_link, :map
    end
  end
end
