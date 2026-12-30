defmodule Pinchflat.Repo.RetryBlockedDownloadsTest do
  use Pinchflat.DataCase

  import Pinchflat.MediaFixtures

  Code.require_file("priv/repo/migrations/20261230000001_retry_downloads_youtube_blocked.exs")
  alias Pinchflat.Repo.Migrations.RetryDownloadsYoutubeBlocked

  defp failed(last_error, attrs \\ %{}) do
    media_item_fixture(
      Map.merge(
        %{
          media_filepath: nil,
          prevent_download: true,
          download_prevented_reason: "permanent_error",
          error_type: "permanent",
          last_error: last_error
        },
        attrs
      )
    )
  end

  defp migrate do
    Ecto.Migration.Runner.run(Repo, Repo.config(), 20_261_230_000_001, RetryDownloadsYoutubeBlocked, :forward, :up, :up,
      log: false
    )
  end

  test "only videos YouTube refused for a while get another try" do
    blocked = [
      failed("ERROR: [youtube] abc: Sign in to confirm you’re not a bot. Use --cookies"),
      failed("WARNING: x\nERROR: [youtube] abc: Video unavailable. This content isn't available, try again later.")
    ]

    kept = [
      failed("ERROR: [youtube] abc: Private video"),
      failed("ERROR: [youtube] abc: Sign in to confirm your age"),
      failed("WARNING: HTTP Error 429\nERROR: [youtube] abc: Video unavailable"),
      failed("ERROR: [youtube] abc: Sign in to confirm you’re not a bot", %{download_prevented_reason: "manual"})
    ]

    migrate()

    for item <- blocked do
      assert %{prevent_download: false, download_prevented_reason: nil, error_type: "transient"} = Repo.reload!(item)
    end

    for item <- kept, do: assert(%{prevent_download: true, error_type: "permanent"} = Repo.reload!(item))
  end
end
