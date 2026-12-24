defmodule Pinchflat.Repo.Migrations.BackfillPreventedReasons do
  use Ecto.Migration

  # Videos blocked before the reason was recorded (or by "Delete files and don't download
  # again", which didn't record one). A scan treats a missing reason as "never decided" and
  # switches the video back on, so work out what it must have been.
  def up do
    execute("""
    UPDATE media_items
    SET download_prevented_reason =
      CASE
        WHEN error_type = 'permanent' THEN 'permanent_error'
        WHEN culled_at IS NOT NULL THEN 'retention'
        WHEN availability IN ('subscriber_only', 'premium_only', 'needs_auth') THEN 'policy_members'
        ELSE 'manual'
      END
    WHERE prevent_download = true AND download_prevented_reason IS NULL
    """)
  end

  # The old state can't be told apart from a reason that was recorded properly
  def down, do: :ok
end
