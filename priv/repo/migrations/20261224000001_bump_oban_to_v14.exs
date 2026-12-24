defmodule Pinchflat.Repo.Migrations.BumpObanToV14 do
  use Ecto.Migration

  # Oban 2.24 needs its version 14 tables. Without this the app starts, but no job runs.
  def up do
    Oban.Migration.up(version: 14)
  end

  def down do
    Oban.Migration.down(version: 13)
  end
end
