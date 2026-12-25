defmodule Pinchflat.HousekeepingTest do
  use PinchflatWeb.ConnCase, async: false

  import Pinchflat.MediaFixtures

  alias Pinchflat.Backups
  alias Pinchflat.Settings
  alias Pinchflat.Health.Monitor
  alias Pinchflat.Utils.TempFiles
  alias Pinchflat.Utils.FilesystemUtils
  alias Pinchflat.HousekeepingWorker
  alias Pinchflat.Backups.AutomaticBackupWorker
  alias Pinchflat.Downloading.MediaDownloadWorker

  @moduletag :tmp_dir

  defp put_env(key, value) do
    before = Application.fetch_env(:pinchflat, key)

    on_exit(fn ->
      case before do
        {:ok, value} -> Application.put_env(:pinchflat, key, value)
        :error -> Application.delete_env(:pinchflat, key)
      end
    end)

    Application.put_env(:pinchflat, key, value)
  end

  describe "temporary files" do
    setup %{tmp_dir: tmp_dir}, do: put_env(:tmpfile_directory, tmp_dir)

    test "old ones go, new ones and yt-dlp's cache stay", %{tmp_dir: tmp_dir} do
      old = FilesystemUtils.generate_metadata_tmpfile(:json)
      new = FilesystemUtils.generate_metadata_tmpfile(:json)
      cache = Path.join([tmp_dir, "yt-dlp-cache", "player.json"])
      FilesystemUtils.write_p!(cache, "")
      for file <- [old, cache], do: File.touch!(file, System.os_time(:second) - 2 * 86_400)

      assert :ok = perform_job(HousekeepingWorker, %{})

      refute File.exists?(old)
      refute File.exists?(Path.dirname(old))
      assert File.exists?(new)
      assert File.exists?(cache)

      TempFiles.delete_all()
      refute File.exists?(new)
      assert File.exists?(cache)
    end

    test "what a stopped yt-dlp had unpacked goes after two days", %{tmp_dir: tmp_dir} do
      [old, new, other] = for name <- ~w(_MEI1old _MEI2new other), do: Path.join(tmp_dir, name)
      for folder <- [old, new, other], do: FilesystemUtils.write_p!(Path.join(folder, "lib/python.so"), "")
      for folder <- [old, other], do: File.touch!(folder, System.os_time(:second) - 3 * 86_400)

      assert TempFiles.delete_unpacked_programs(directory: tmp_dir) == 1
      assert Enum.map([old, new, other], &File.exists?/1) == [false, true, true]

      assert TempFiles.delete_unpacked_programs(directory: tmp_dir, hours: 0) == 1
      assert Enum.map([new, other], &File.exists?/1) == [false, true]
    end

    test "running yt-dlp leaves nothing behind", %{tmp_dir: tmp_dir} do
      assert {:ok, _} = Pinchflat.YtDlp.CommandRunner.run("https://example.com", :foo, [], "%(id)s")

      assert [] = Path.wildcard(Path.join(tmp_dir, "**/*.json"))
    end
  end

  describe "automatic backups" do
    setup %{tmp_dir: tmp_dir}, do: put_env(:backup_directory, tmp_dir)

    if System.find_executable("pg_dump") do
      test "are made, and don't push out the ones made by hand", %{tmp_dir: tmp_dir} do
        before = System.get_env("DATABASE_URL")
        config = Pinchflat.Repo.config()

        System.put_env(
          "DATABASE_URL",
          "ecto://#{config[:username]}:#{config[:password]}@#{config[:hostname]}:#{config[:port] || 5432}/#{config[:database]}"
        )

        on_exit(fn ->
          if before, do: System.put_env("DATABASE_URL", before), else: System.delete_env("DATABASE_URL")
        end)

        for n <- 10..22 do
          file = Path.join(tmp_dir, "pinchfork-automatic-2026-01-#{n}T00-00-00.sql.gz")
          File.write!(file, "")
          File.touch!(file, {{2026, 1, n}, {0, 0, 0}})
        end

        by_hand = Path.join(tmp_dir, "pinchfork-backup-2020-01-01T00-00-00.sql.gz")
        File.write!(by_hand, "")
        File.touch!(by_hand, {{2020, 1, 1}, {0, 0, 0}})

        assert :ok = perform_job(AutomaticBackupWorker, %{})

        kinds = Backups.list_backups() |> Enum.frequencies_by(& &1.kind)
        assert kinds == %{automatic: Backups.max_backups(), manual: 1}
        assert %{kind: :automatic, size_bytes: size} = hd(Backups.list_backups())
        assert size > 100
      end
    end

    test "can be turned off on the Backup page", %{conn: conn} do
      assert conn |> get(~p"/system/backup") |> html_response(200) =~ "Automatic backups are on"

      post(conn, ~p"/system/backup/automatic?on=false")

      assert conn |> get(~p"/system/backup") |> html_response(200) =~ "Automatic backups are off"
      assert :ok = perform_job(AutomaticBackupWorker, %{})
      assert [] = Backups.list_backups()
      Settings.set(automatic_backups: true)
    end
  end

  describe "the downloads folder" do
    setup do
      on_exit(fn -> Monitor.remember(nil) end)
    end

    defp usage(free), do: %{path: "/downloads", total: 1_000_000_000_000, used: 0, free: free, used_pct: 1}

    test "is a problem when the disk is nearly full", %{} do
      assert Monitor.check(usage: usage(500_000_000_000)) == nil
      assert Monitor.check(usage: usage(12_000_000_000)) == {:disk_low, 12_000_000_000}
      assert Monitor.check(usage: usage(1_000_000_000)) == {:disk_full, 1_000_000_000}
    end

    test "is a problem when it's empty, but only once there are videos", %{tmp_dir: tmp_dir} do
      put_env(:media_directory, tmp_dir)
      assert Monitor.check(usage: usage(500_000_000_000)) == nil

      media_item_fixture()
      assert Monitor.check(usage: usage(500_000_000_000)) == :folder_unavailable
    end

    test "can be confirmed by someone who emptied it", %{conn: conn, tmp_dir: tmp_dir} do
      put_env(:media_directory, tmp_dir)
      media_item_fixture()
      Monitor.remember(:folder_unavailable)
      assert conn |> get(~p"/sources") |> html_response(200) =~ "downloads folder can't be reached"

      post(conn, ~p"/system/downloads_folder_is_fine")

      refute Monitor.current_problem() == :folder_unavailable
      assert Pinchflat.Media.FileSyncing.media_folder_available?()
    end

    test "stops downloads until it's fixed, and every page says so", %{conn: conn} do
      media_item = media_item_fixture(%{media_filepath: nil})

      Monitor.remember({:disk_full, 1_000_000_000})
      assert {:snooze, _} = perform_job(MediaDownloadWorker, %{id: media_item.id})
      html = conn |> get(~p"/sources") |> html_response(200)
      assert html =~ "The disk is full"
      assert html =~ "Only 1.0 GB left"

      Monitor.remember(nil)
      refute conn |> get(~p"/sources") |> html_response(200) =~ "downloads-banner"
    end
  end
end
