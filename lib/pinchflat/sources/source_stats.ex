defmodule Pinchflat.Sources.SourceStats do
  @moduledoc """
  A source's numbers: how many of its videos are downloaded, waiting, left out and why.
  """

  use Pinchflat.Media.MediaQuery

  alias Pinchflat.Repo
  alias Pinchflat.Sources.Source
  alias Pinchflat.Media.MediaItem
  alias Pinchflat.Media.SkipReason

  @doc """
  Every video is in exactly one of downloaded, pending, failed, prevented, retrying and skipped.

  Returns map()
  """
  def counts(%Source{} = source) do
    base_stats =
      from(mi in MediaItem,
        where: mi.source_id == ^source.id,
        select: %{
          total: count(mi.id),
          downloaded: count(fragment("CASE WHEN ? IS NOT NULL THEN 1 END", mi.media_filepath)),
          # Permanently failed items also have prevent_download = true, so exclude them from
          # the prevented count to avoid double-counting across the two buckets.
          failed: count(fragment("CASE WHEN ?::text = 'permanent' THEN 1 END", mi.error_type)),
          # Only count items the USER explicitly prevented — manual eye-off or user script.
          # Policy-stamped items (policy_members, policy_public, etc.) are system-driven and
          # belong in the skipped bucket, not here.
          prevented:
            count(fragment("CASE WHEN ?::text IN ('manual', 'user_script') THEN 1 END", mi.download_prevented_reason)),
          # Retrying items have a transient error but are not yet downloaded or prevented.
          # We track them so they can be subtracted when computing the skipped remainder.
          retrying:
            count(
              fragment(
                "CASE WHEN ?::text = 'transient' AND ? IS NULL AND ? = false THEN 1 END",
                mi.error_type,
                mi.media_filepath,
                mi.prevent_download
              )
            )
        }
      )
      |> Repo.one()

    # Joins through source → media_profile, so shorts, livestreams, members-only content and
    # videos from before the start date are NOT counted as pending.
    pending = source |> pending_query() |> Repo.aggregate(:count, :id)

    # Skipped = items the system filtered out, evaluated on the fly rather than stored: what's
    # left after all other known states.
    skipped =
      base_stats.total - base_stats.downloaded - pending -
        base_stats.failed - base_stats.prevented - base_stats.retrying

    Map.merge(base_stats, %{pending: pending, skipped: skipped})
  end

  @doc """
  Why the "skipped" videos were left out. Nothing stores this per video (the download rules
  are evaluated on the fly), so it's worked out here with the same rules as
  MediaQuery.pending/0, first match wins. Needs the media profile preloaded.

  Returns [{reason, count}] in display order.
  """
  def skip_reasons(%Source{} = source) do
    pending_ids = source |> pending_query() |> select([mi], mi.id) |> Repo.all() |> MapSet.new()

    from(mi in MediaItem,
      where: mi.source_id == ^source.id and is_nil(mi.media_filepath),
      where: is_nil(mi.error_type) or fragment("?::text <> 'permanent'", mi.error_type),
      where:
        is_nil(mi.download_prevented_reason) or
          fragment("?::text NOT IN ('manual', 'user_script')", mi.download_prevented_reason),
      # Retrying items have their own bucket
      where: fragment("NOT (COALESCE(?::text = 'transient', false) AND ? = false)", mi.error_type, mi.prevent_download)
    )
    |> Repo.all()
    |> Enum.reject(&MapSet.member?(pending_ids, &1.id))
    |> Enum.frequencies_by(&SkipReason.for_item(&1, source, source.media_profile))
    |> Enum.sort_by(fn {reason, _} -> Enum.find_index(SkipReason.order(), &(&1 == reason)) end)
  end

  defp pending_query(source) do
    MediaQuery.new()
    |> MediaQuery.require_assoc(:media_profile)
    |> where(^MediaQuery.for_source(source))
    |> where(^dynamic(^MediaQuery.staged_pending()))
  end
end
