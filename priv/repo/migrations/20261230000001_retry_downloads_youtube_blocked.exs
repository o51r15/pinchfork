defmodule Pinchflat.Repo.Migrations.RetryDownloadsYoutubeBlocked do
  use Ecto.Migration

  # YouTube refusing requests for a while used to count as a permanent failure, which turned the
  # video off. Those go back to waiting for another try. Same wording as
  # ErrorText.temporary_block?/1, and like there only what comes after "ERROR:" counts.
  def up do
    execute("""
    UPDATE media_items
    SET prevent_download = false,
        download_prevented_reason = NULL,
        error_type = 'transient'
    WHERE media_filepath IS NULL
      AND error_type = 'permanent'
      AND download_prevented_reason = 'permanent_error'
      AND coalesce(substring(last_error from 'ERROR:.*'), last_error) ~*
        'confirm you.{1,3}re not a bot|try again later|rate.?limited|HTTP Error 429|too many requests|captcha challenge'
    """)
  end

  def down, do: :ok
end
