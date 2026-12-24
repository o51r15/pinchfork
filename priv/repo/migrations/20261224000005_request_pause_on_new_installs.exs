defmodule Pinchflat.Repo.Migrations.RequestPauseOnNewInstalls do
  use Ecto.Migration

  # New installs were meant to start with a 60-second pause between requests to YouTube, but the
  # settings row is made by an earlier migration, before the default changed, so they got 0.
  # Only for an install that hasn't been set up yet: anywhere else, the pause is a choice.
  def up do
    execute("""
    UPDATE settings SET extractor_sleep_interval_seconds = 60
    WHERE onboarding = true
      AND extractor_sleep_interval_seconds = 0
      AND NOT EXISTS (SELECT 1 FROM sources)
    """)
  end

  def down, do: :ok
end
