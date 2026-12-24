defmodule Pinchflat.FastIndexing.FailedLookupTest do
  use Pinchflat.DataCase

  import Pinchflat.SourcesFixtures

  alias Pinchflat.FastIndexing.FailedLookup
  alias Pinchflat.FastIndexing.FastIndexingHelpers

  @hour 3600
  @day 24 * @hour

  describe "retry_in/2" do
    test "a premiere is tried when it starts, and at least once a day" do
      assert FailedLookup.retry_in("ERROR: [youtube] abc: Premieres in 30 minutes", 1) == 35 * 60
      assert FailedLookup.retry_in("ERROR: [youtube] abc: Premieres in 3 hours", 9) == 3 * @hour + 300
      assert FailedLookup.retry_in("ERROR: This live event will begin in 5 days.", 1) == @day
      assert FailedLookup.retry_in("ERROR: This live event will begin in a few moments.", 1) == 600
    end

    test "a video that can't be watched is tried less and less often" do
      message = "ERROR: The uploader has not made this video available in your country"

      assert Enum.map(1..5, &FailedLookup.retry_in(message, &1)) ==
               [6 * @hour, @day, 3 * @day, 7 * @day, 7 * @day]
    end

    test "anything else is tried again soon, then slower, up to a day" do
      message = "ERROR: Unable to download webpage: timed out"

      assert Enum.map([1, 2, 3], &FailedLookup.retry_in(message, &1)) == [600, 1200, 2400]
      assert FailedLookup.retry_in(message, 50) == @day
    end
  end

  test "knows which failures are about the video itself" do
    assert FailedLookup.expected?("ERROR: [youtube] abc: Premieres in 2 days")
    assert FailedLookup.expected?("ERROR: [youtube] abc: Video unavailable")
    refute FailedLookup.expected?("ERROR: Unable to download webpage: timed out")
  end

  describe "Fast Indexing" do
    setup do
      stub(HTTPClientMock, :get, fn _url -> {:ok, "<yt:videoId>test_1</yt:videoId>"} end)

      {:ok, source: source_fixture()}
    end

    test "doesn't ask about the same video again until it's due", %{source: source} do
      expect(YtDlpRunnerMock, :run, 1, fn _url, :get_media_attributes, _opts, _ot, _addl ->
        {:error, "ERROR: [youtube] test_1: Premieres in 3 hours\n", 1}
      end)

      for _ <- 1..3, do: assert([] = FastIndexingHelpers.index_and_kickoff_downloads(source))

      assert [%{media_id: "test_1", attempts: 1}] = Repo.all(FailedLookup)
    end

    test "adds the video once it's due and can be looked up", %{source: source} do
      FailedLookup.record(source, "test_1", "ERROR: Premieres in 3 hours")
      Repo.update_all(FailedLookup, set: [retry_at: DateTime.add(DateTime.utc_now(:second), -60)])

      expect(YtDlpRunnerMock, :run, 1, fn _url, :get_media_attributes, _opts, _ot, _addl ->
        {:ok, media_attributes_return_fixture()}
      end)

      assert [_media_item] = FastIndexingHelpers.index_and_kickoff_downloads(source)
      assert [] = Repo.all(FailedLookup)
    end

    test "carries on when the feed can't be reached", %{source: source} do
      expect(HTTPClientMock, :get, fn _url -> {:error, "HTTP request failed: timeout"} end)

      assert [] = FastIndexingHelpers.index_and_kickoff_downloads(source)
    end
  end

  defp media_attributes_return_fixture, do: Pinchflat.MediaFixtures.media_attributes_return_fixture()
end
