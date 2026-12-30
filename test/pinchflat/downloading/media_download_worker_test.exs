defmodule Pinchflat.Downloading.MediaDownloadWorkerTest do
  use Pinchflat.DataCase

  import Pinchflat.MediaFixtures

  alias Pinchflat.Media
  alias Pinchflat.Sources
  alias Pinchflat.Utils.FilesystemUtils
  alias Pinchflat.Downloading.MediaDownloadWorker

  setup do
    stub(YtDlpRunnerMock, :run, fn
      _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
      _url, :download_thumbnail, _opts, _ot, _addl -> {:ok, ""}
      _url, :download, _opts, _ot, _addl -> {:ok, render_metadata(:media_metadata)}
    end)

    stub(UserScriptRunnerMock, :run, fn _event_type, _data -> {:ok, "", 0} end)
    stub(HTTPClientMock, :get, fn _url, _headers, _opts -> {:ok, ""} end)

    media_item =
      %{media_filepath: nil}
      |> media_item_fixture()
      |> Repo.preload([:metadata, source: :media_profile])

    {:ok, %{media_item: media_item}}
  end

  describe "kickoff_with_task/2" do
    test "starts the worker", %{media_item: media_item} do
      assert [] = all_enqueued(worker: MediaDownloadWorker)
      assert {:ok, _} = MediaDownloadWorker.kickoff_with_task(media_item)
      assert [_] = all_enqueued(worker: MediaDownloadWorker)
    end

    test "attaches a task", %{media_item: media_item} do
      assert {:ok, task} = MediaDownloadWorker.kickoff_with_task(media_item)
      assert task.media_item_id == media_item.id
    end

    test "can be called with additional job arguments", %{media_item: media_item} do
      job_args = %{"force" => true}

      assert {:ok, _} = MediaDownloadWorker.kickoff_with_task(media_item, job_args)

      assert_enqueued(worker: MediaDownloadWorker, args: %{"id" => media_item.id, "force" => true})
    end

    test "has a priority of 5 by default", %{media_item: media_item} do
      assert {:ok, _} = MediaDownloadWorker.kickoff_with_task(media_item)

      [job] = all_enqueued(worker: MediaDownloadWorker, args: %{"id" => media_item.id})

      assert job.priority == 5
    end

    test "priority can be set", %{media_item: media_item} do
      assert {:ok, _} = MediaDownloadWorker.kickoff_with_task(media_item, %{}, priority: 0)

      [job] = all_enqueued(worker: MediaDownloadWorker, args: %{"id" => media_item.id})

      assert job.priority == 0
    end
  end

  describe "perform/1" do
    setup do
      stub(YtDlpRunnerMock, :run, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:ok, render_metadata(:media_metadata)}
        _url, :download_thumbnail, _opts, _ot, _addl -> {:ok, ""}
      end)

      :ok
    end

    test "saves attributes to the media_item", %{media_item: media_item} do
      assert media_item.media_filepath == nil
      perform_job(MediaDownloadWorker, %{id: media_item.id})
      media_item = Repo.reload(media_item)

      assert media_item.media_filepath != nil
    end

    test "saves the metadata to the media_item", %{media_item: media_item} do
      assert media_item.metadata == nil
      perform_job(MediaDownloadWorker, %{id: media_item.id})
      assert Repo.reload(media_item).metadata != nil
    end

    test "won't double-schedule downloading jobs", %{media_item: media_item} do
      Oban.insert(MediaDownloadWorker.new(%{id: media_item.id}))
      Oban.insert(MediaDownloadWorker.new(%{id: media_item.id}))

      assert [_] = all_enqueued(worker: MediaDownloadWorker)
    end

    test "sets the job to retryable if the download fails", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 2, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:error, "error"}
      end)

      Oban.Testing.with_testing_mode(:inline, fn ->
        {:ok, job} = Oban.insert(MediaDownloadWorker.new(%{id: media_item.id}))

        assert job.state == "retryable"
      end)
    end

    test "sets the job to retryable if the download failed and was retried", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 2, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:error, "Unable to communicate with SponsorBlock", 1}
      end)

      Oban.Testing.with_testing_mode(:inline, fn ->
        {:ok, job} = Oban.insert(MediaDownloadWorker.new(%{id: media_item.id}))

        assert job.state == "retryable"
      end)
    end

    test "does not set the job to retryable if retrying wouldn't fix the issue", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 2, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:error, "Something something Video unavailable something something", 1}
      end)

      Oban.Testing.with_testing_mode(:inline, fn ->
        {:ok, job} = Oban.insert(MediaDownloadWorker.new(%{id: media_item.id, quality_upgrade?: true}))

        assert job.state == "completed"
      end)
    end

    test "tries again in an hour or more if youtube thinks you're a bot", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 2, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:error, "Sign in to confirm you're not a bot", 1}
      end)

      # Through the real queue: the inline testing mode leaves out the wait
      {:ok, job} = Oban.insert(MediaDownloadWorker.new(%{id: media_item.id}))
      assert %{failure: 1} = Oban.drain_queue(queue: :media_fetching)

      job = Repo.reload!(job)
      assert job.state == "retryable"
      assert DateTime.diff(job.scheduled_at, DateTime.utc_now(), :minute) in 59..75

      media_item = Repo.reload!(media_item)
      assert media_item.error_type == "transient"
      refute media_item.prevent_download
    end

    test "other errors are tried again soon", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 2, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:error, "HTTP Error 403: Forbidden", 1}
      end)

      {:ok, job} = Oban.insert(MediaDownloadWorker.new(%{id: media_item.id}))
      assert %{failure: 1} = Oban.drain_queue(queue: :media_fetching)

      job = Repo.reload!(job)
      assert job.state == "retryable"
      assert DateTime.diff(job.scheduled_at, DateTime.utc_now(), :minute) < 5
    end

    test "does not set the job to retryable you aren't a member", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 2, fn
        _url, :get_downloadable_status, _opts, _ot, _addl ->
          {:ok, "{}"}

        _url, :download, _opts, _ot, _addl ->
          {:error, "This video is available to this channel's members on level: foo", 1}
      end)

      Oban.Testing.with_testing_mode(:inline, fn ->
        {:ok, job} = Oban.insert(MediaDownloadWorker.new(%{id: media_item.id, quality_upgrade?: true}))

        assert job.state == "completed"
      end)
    end

    test "ensures error are returned in a 2-item tuple", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 2, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:error, "error", 1}
      end)

      assert {:error, :download_failed} = perform_job(MediaDownloadWorker, %{id: media_item.id})
    end

    test "does not download if the source is set to not download", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 0, fn _url, :download, _opts, _ot, _addl -> :ok end)

      Sources.update_source(media_item.source, %{download_media: false})

      perform_job(MediaDownloadWorker, %{id: media_item.id})
    end

    test "does not download if the media item is set to not download", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 0, fn _url, :download, _opts, _ot, _addl -> :ok end)

      Media.update_media_item(media_item, %{prevent_download: true})

      perform_job(MediaDownloadWorker, %{id: media_item.id})
    end

    test "saves the file's size to the database", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 3, fn
        _url, :get_downloadable_status, _opts, _ot, _addl ->
          {:ok, "{}"}

        _url, :download, _opts, _ot, _addl ->
          metadata = render_parsed_metadata(:media_metadata)
          FilesystemUtils.write_p!(metadata["filepath"], "test")

          {:ok, Phoenix.json_library().encode!(metadata)}

        _url, :download_thumbnail, _opts, _ot, _addl ->
          {:ok, ""}
      end)

      perform_job(MediaDownloadWorker, %{id: media_item.id})
      media_item = Repo.reload(media_item)

      assert media_item.media_size_bytes > 0
    end

    test "does not set redownloaded_at by default", %{media_item: media_item} do
      perform_job(MediaDownloadWorker, %{id: media_item.id})
      media_item = Repo.reload(media_item)

      assert media_item.media_redownloaded_at == nil
    end

    test "does not blow up if the record doesn't exist" do
      assert :ok = perform_job(MediaDownloadWorker, %{id: 0})
    end

    test "sets the no_force_overwrites runner option", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 3, fn
        _url, :get_downloadable_status, _opts, _ot, _addl ->
          {:ok, "{}"}

        _url, :download, opts, _ot, _addl ->
          assert :no_force_overwrites in opts
          refute :force_overwrites in opts

          {:ok, render_metadata(:media_metadata)}

        _url, :download_thumbnail, _opts, _ot, _addl ->
          {:ok, ""}
      end)

      perform_job(MediaDownloadWorker, %{id: media_item.id})
    end

    test "does not download if the media item isn't pending download", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 0, fn _url, :download, _opts, _ot, _addl -> :ok end)

      Media.update_media_item(media_item, %{media_filepath: "foo.mp4"})

      perform_job(MediaDownloadWorker, %{id: media_item.id})
    end
  end

  describe "perform/1 when testing non-downloadable media" do
    test "does not retry the job if the media is currently not downloadable", %{media_item: media_item} do
      stub(YtDlpRunnerMock, :run, fn _url, :get_downloadable_status, _opts, _ot, _addl ->
        {:ok, Phoenix.json_library().encode!(%{"live_status" => "is_live"})}
      end)

      Oban.Testing.with_testing_mode(:inline, fn ->
        {:ok, job} = Oban.insert(MediaDownloadWorker.new(%{id: media_item.id}))

        assert job.state == "completed"
      end)
    end
  end

  describe "perform/1 when testing forced downloads" do
    test "ignores 'prevent_download' if forced", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 3, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:ok, render_metadata(:media_metadata)}
        _url, :download_thumbnail, _opts, _ot, _addl -> {:ok, ""}
      end)

      Sources.update_source(media_item.source, %{download_media: false})
      Media.update_media_item(media_item, %{prevent_download: true})

      perform_job(MediaDownloadWorker, %{id: media_item.id, force: true})
    end

    test "ignores whether the media item is pending when forced", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 3, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:ok, render_metadata(:media_metadata)}
        _url, :download_thumbnail, _opts, _ot, _addl -> {:ok, ""}
      end)

      Media.update_media_item(media_item, %{media_filepath: "foo.mp4"})

      perform_job(MediaDownloadWorker, %{id: media_item.id, force: true})
    end

    test "sets force_overwrites runner option", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 3, fn
        _url, :get_downloadable_status, _opts, _ot, _addl ->
          {:ok, "{}"}

        _url, :download, opts, _ot, _addl ->
          assert :force_overwrites in opts
          refute :no_force_overwrites in opts

          {:ok, render_metadata(:media_metadata)}

        _url, :download_thumbnail, _opts, _ot, _addl ->
          {:ok, ""}
      end)

      perform_job(MediaDownloadWorker, %{id: media_item.id, force: true})
    end
  end

  describe "perform/1 when testing re-downloads" do
    test "sets redownloaded_at on the media_item", %{media_item: media_item} do
      perform_job(MediaDownloadWorker, %{id: media_item.id, quality_upgrade?: true})
      media_item = Repo.reload(media_item)

      assert media_item.media_redownloaded_at != nil
    end

    test "ignores whether the media item is pending when re-downloaded", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 3, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:ok, render_metadata(:media_metadata)}
        _url, :download_thumbnail, _opts, _ot, _addl -> {:ok, ""}
      end)

      Media.update_media_item(media_item, %{media_filepath: "foo.mp4"})

      perform_job(MediaDownloadWorker, %{id: media_item.id, quality_upgrade?: true})
    end

    test "doesn't redownload if the source is set to not download", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 0, fn _url, :download, _opts, _ot, _addl -> :ok end)

      Sources.update_source(media_item.source, %{download_media: false})

      perform_job(MediaDownloadWorker, %{id: media_item.id, quality_upgrade?: true})
    end

    test "doesn't redownload if the media item is set to not download", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 0, fn _url, :download, _opts, _ot, _addl -> :ok end)

      Media.update_media_item(media_item, %{prevent_download: true})

      perform_job(MediaDownloadWorker, %{id: media_item.id, quality_upgrade?: true})
    end

    test "sets force_overwrites runner option", %{media_item: media_item} do
      expect(YtDlpRunnerMock, :run, 3, fn
        _url, :get_downloadable_status, _opts, _ot, _addl ->
          {:ok, "{}"}

        _url, :download, opts, _ot, _addl ->
          assert :force_overwrites in opts
          refute :no_force_overwrites in opts

          {:ok, render_metadata(:media_metadata)}

        _url, :download_thumbnail, _opts, _ot, _addl ->
          {:ok, ""}
      end)

      perform_job(MediaDownloadWorker, %{id: media_item.id, force: true})
    end

    test "deletes old files if the media item has been updated" do
      expect(YtDlpRunnerMock, :run, 3, fn
        _url, :get_downloadable_status, _opts, _ot, _addl ->
          {:ok, "{}"}

        _url, :download, _opts, _ot, _addl ->
          tmp_media_item = media_item_with_attachments()
          metadata = render_parsed_metadata(:media_metadata)
          metadata = Map.put(metadata, "filepath", tmp_media_item.media_filepath)

          {:ok, Phoenix.json_library().encode!(metadata)}

        _url, :download_thumbnail, _opts, _ot, _addl ->
          {:ok, ""}
      end)

      old_media_item = media_item_with_attachments()
      perform_job(MediaDownloadWorker, %{id: old_media_item.id, force: true})
      updated_media_item = Repo.reload(old_media_item)

      assert updated_media_item.media_filepath != old_media_item.media_filepath
      refute File.exists?(old_media_item.media_filepath)
      assert File.exists?(updated_media_item.media_filepath)
    end
  end

  describe "perform/1 when testing user script callbacks" do
    test "calls the media_pre_download user script runner", %{media_item: media_item} do
      expect(UserScriptRunnerMock, :run, fn :media_pre_download, data ->
        assert data.id == media_item.id

        {:ok, "", 0}
      end)

      expect(UserScriptRunnerMock, :run, fn :media_downloaded, _ -> {:ok, "", 0} end)

      perform_job(MediaDownloadWorker, %{id: media_item.id})
    end

    test "does not download the media if the pre-download script returns an error", %{media_item: media_item} do
      expect(UserScriptRunnerMock, :run, fn :media_pre_download, _ -> {:ok, "", 1} end)

      assert :ok = perform_job(MediaDownloadWorker, %{id: media_item.id})
      media_item = Repo.reload!(media_item)

      refute media_item.media_filepath
      assert media_item.prevent_download
    end

    test "downloads media if the pre-download script is not present", %{media_item: media_item} do
      expect(UserScriptRunnerMock, :run, fn :media_pre_download, _ -> {:ok, :no_executable} end)
      expect(UserScriptRunnerMock, :run, fn :media_downloaded, _ -> {:ok, :no_executable} end)

      assert :ok = perform_job(MediaDownloadWorker, %{id: media_item.id})
      media_item = Repo.reload!(media_item)

      assert media_item.media_filepath
      refute media_item.prevent_download
    end

    test "calls the media_downloaded user script runner", %{media_item: media_item} do
      expect(UserScriptRunnerMock, :run, fn :media_pre_download, _ -> {:ok, "", 0} end)

      expect(UserScriptRunnerMock, :run, fn :media_downloaded, data ->
        assert data.id == media_item.id

        {:ok, "", 0}
      end)

      perform_job(MediaDownloadWorker, %{id: media_item.id})
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # GROUP 1b: Error string classification lock tests
  #
  # These tests lock the EXACT strings that drive permanent-failure and PO-token
  # classification so that a future yt-dlp wording change causes a test failure
  # instead of silently misclassifying in production.
  #
  # The recoverable_cookie_errors list ("Sign in to confirm", "This video is
  # available to this channel's members") is covered by
  # MediaDownloaderTest "when testing cookie retries" — not duplicated here.
  # ──────────────────────────────────────────────────────────────────────────

  describe "action_on_error/2 — YouTube refusing requests for now" do
    test "is tried again, whatever permanent failure it sounds like", %{media_item: media_item} do
      messages = [
        "ERROR: [youtube] abc: Sign in to confirm you’re not a bot. Use --cookies-from-browser or --cookies",
        "ERROR: [youtube] abc: Video unavailable. This content isn't available, try again later. The current session " <>
          "has been rate-limited by YouTube for up to an hour.",
        "ERROR: [youtube] abc: This video is not available. YouTube is requiring a captcha challenge before playback",
        "ERROR: unable to download video data: HTTP Error 429: Too Many Requests"
      ]

      for message <- messages do
        stub(YtDlpRunnerMock, :run, fn
          _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
          _url, :download, _opts, _ot, _addl -> {:error, message, 1}
        end)

        assert {:error, :youtube_blocked} = perform_job(MediaDownloadWorker, %{id: media_item.id})

        reloaded = Repo.reload!(media_item)
        assert reloaded.error_type == "transient", message
        refute reloaded.prevent_download, message
        assert reloaded.last_error == message
      end
    end

    test "a warning about it doesn't hide a real permanent failure", %{media_item: media_item} do
      message =
        "WARNING: [youtube] HTTP Error 429: Too Many Requests. Retrying (1/3)...\nERROR: [youtube] abc: Private video"

      stub(YtDlpRunnerMock, :run, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:error, message, 1}
      end)

      assert {:ok, :non_retry} = perform_job(MediaDownloadWorker, %{id: media_item.id})
      assert Repo.reload!(media_item).error_type == "permanent"
    end
  end

  describe "action_on_error/2 — permanent failure string classification" do
    test "each permanent failure string sets error_type permanent and prevents re-download",
         %{media_item: media_item} do
      permanent_strings = [
        # Deleted / removed
        "Video unavailable",
        "This video has been removed",
        "This video is not available",
        # Auth / age-gated
        "Sign in to confirm your age",
        "age-restricted",
        "requires payment",
        # Members / premium (members-only errors are skipped, not failed, when the source
        # doesn't download members-only videos; see the members-only tests below)
        "premium",
        # Geo-blocked
        "not available in your country",
        "not available in your region",
        # Private
        "Private video"
      ]

      for string <- permanent_strings do
        # Reset the item state before each string so assertions are clean.
        {:ok, item} =
          Media.update_media_item(media_item, %{
            prevent_download: false,
            error_type: nil,
            last_error: nil
          })

        stub(YtDlpRunnerMock, :run, fn
          _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
          # Wrap the string so we confirm substring matching works
          _url, :download, _opts, _ot, _addl -> {:error, "context: #{string} (detail)", 1}
        end)

        # The permanent branch returns {:ok, :non_retry}, which Oban treats as success. We assert
        # on the PERSISTED effects (error_type + prevent_download) rather than the raw worker
        # return — that mirrors the existing permanent-failure tests in this file, and
        # prevent_download == true is itself proof the non-retry branch ran.
        perform_job(MediaDownloadWorker, %{id: item.id, quality_upgrade?: true})

        item = Repo.reload(item)

        assert item.error_type == "permanent",
               "Expected error_type == \"permanent\" for string: #{inspect(string)}"

        assert item.prevent_download == true,
               "Expected prevent_download == true for string: #{inspect(string)}"
      end
    end
  end

  describe "action_on_error/2 — PO token string classification" do
    test "each PO token error string classifies as transient and does not prevent re-download",
         %{media_item: media_item} do
      po_token_strings = [
        "PO Token",
        "po_token",
        "youtubepot",
        "requires a GVS"
      ]

      for string <- po_token_strings do
        {:ok, item} =
          Media.update_media_item(media_item, %{
            prevent_download: false,
            error_type: nil,
            last_error: nil
          })

        stub(YtDlpRunnerMock, :run, fn
          _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
          _url, :download, _opts, _ot, _addl -> {:error, "context: #{string} (detail)", 1}
        end)

        # perform_job returns {:error, :download_failed} when action_on_error yields {:error, :download_failed}
        assert {:error, :download_failed} ==
                 perform_job(MediaDownloadWorker, %{id: item.id, quality_upgrade?: true}),
               "Expected {:error, :download_failed} (retryable) for PO token string: #{inspect(string)}"

        item = Repo.reload(item)

        assert item.error_type == "transient",
               "Expected error_type == \"transient\" for string: #{inspect(string)}"

        assert item.prevent_download == false,
               "Expected prevent_download == false for string: #{inspect(string)}"
      end
    end
  end

  describe "members-only errors" do
    setup do
      stub(YtDlpRunnerMock, :run, fn
        _url, :get_downloadable_status, _opts, _ot, _addl ->
          {:ok, "{}"}

        _url, :download, _opts, _ot, _addl ->
          {:error, "ERROR: [youtube] x: This video is available to this channel's members on level: Elite", 1}
      end)

      :ok
    end

    test "are skipped, not failed, when the source doesn't download members-only videos", %{media_item: media_item} do
      Sources.update_source(media_item.source, %{download_members_videos: false})
      expect(AppriseRunnerMock, :run, 0, fn _, _ -> {:ok, ""} end)

      perform_job(MediaDownloadWorker, %{id: media_item.id})
      item = Repo.reload(media_item)

      assert item.prevent_download
      assert item.download_prevented_reason == "policy_members"
      assert item.error_type == nil
      assert item.availability == "subscriber_only"
      assert item.last_error =~ "members"
    end

    test "a known members-only video that's just 'unavailable' is skipped too", %{media_item: media_item} do
      Sources.update_source(media_item.source, %{download_members_videos: false})
      {:ok, _} = Media.update_media_item(media_item, %{availability: "subscriber_only"})

      stub(YtDlpRunnerMock, :run, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:error, "ERROR: [youtube] x: Video unavailable", 1}
      end)

      perform_job(MediaDownloadWorker, %{id: media_item.id})
      item = Repo.reload(media_item)

      assert item.download_prevented_reason == "policy_members"
      assert item.error_type == nil
    end

    test "fail as before when the source does download members-only videos", %{media_item: media_item} do
      {:ok, _} = Sources.update_source(media_item.source, %{download_members_videos: true})

      perform_job(MediaDownloadWorker, %{id: media_item.id})

      assert Repo.reload(media_item).error_type == "permanent"
    end
  end

  describe "notifications" do
    setup do
      Pinchflat.Settings.set(apprise_server: "ntfys://x")
      Pinchflat.Settings.set(notify_download_finished: true)
      Pinchflat.Settings.set(notify_download_failed: true)

      stub(YtDlpRunnerMock, :run, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:ok, render_metadata(:media_metadata)}
        _url, :download_thumbnail, _opts, _ot, _addl -> {:ok, ""}
      end)

      :ok
    end

    test "a finished download sends Downloaded", %{media_item: media_item} do
      expect(AppriseRunnerMock, :run, fn ["ntfys://x"], opts ->
        assert opts[:title] == "[Pinchfork] Downloaded"
        assert opts[:body] =~ "(#{media_item.source.custom_name})"
        {:ok, ""}
      end)

      perform_job(MediaDownloadWorker, %{id: media_item.id})
    end

    test "a quality upgrade doesn't send Downloaded", %{media_item: media_item} do
      expect(AppriseRunnerMock, :run, 0, fn _, _ -> {:ok, ""} end)

      perform_job(MediaDownloadWorker, %{id: media_item.id, quality_upgrade?: true})
    end

    test "a permanent failure sends Download failed with the reason", %{media_item: media_item} do
      stub(YtDlpRunnerMock, :run, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:error, "WARNING: x\nERROR: [youtube] abc123: Video unavailable", 1}
      end)

      expect(AppriseRunnerMock, :run, fn _, opts ->
        assert opts[:title] == "[Pinchfork] Download failed"
        assert opts[:body] =~ ~r/\): Video unavailable$/
        {:ok, ""}
      end)

      perform_job(MediaDownloadWorker, %{id: media_item.id})
    end

    test "a failure that will be retried sends nothing", %{media_item: media_item} do
      stub(YtDlpRunnerMock, :run, fn
        _url, :get_downloadable_status, _opts, _ot, _addl -> {:ok, "{}"}
        _url, :download, _opts, _ot, _addl -> {:error, "network hiccup", 1}
      end)

      expect(AppriseRunnerMock, :run, 0, fn _, _ -> {:ok, ""} end)

      perform_job(MediaDownloadWorker, %{id: media_item.id})
    end
  end
end
