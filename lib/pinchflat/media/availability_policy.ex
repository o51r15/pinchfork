defmodule Pinchflat.Media.AvailabilityPolicy do
  @moduledoc """
  A source's "Public videos" and "Members-only videos" switches, as a download rule.

  Every way a video gets into the library goes through here (full scans and Fast Indexing),
  and so does changing a switch, so a video is treated the same however and whenever it was
  found.
  """

  import Ecto.Query, warn: false

  alias Pinchflat.Repo
  alias Pinchflat.Tasks
  alias Pinchflat.Sources.Source
  alias Pinchflat.Media.MediaItem

  # Availability values that require membership/authentication
  @members_availability ~w(subscriber_only premium_only needs_auth)

  # The reasons that come from the two switches. "policy_other" (private videos) isn't one:
  # no switch lets those through.
  @switch_reasons ~w(policy_public policy_members)

  @doc """
  Whether a video with this availability is blocked by the source's switches, and why.

  Availability mapping:
    nil                -> treated as public (non-YouTube / unknown sources)
    "public"           -> covered by source.download_public_videos
    "unlisted"         -> treated as public (downloadable, common in archival playlists)
    subscriber_only /
    premium_only /
    needs_auth         -> covered by source.download_members_videos
    private,
    or anything else   -> always blocked

  Returns {prevent_download :: boolean(), reason :: binary() | nil}
  """
  def for_availability(availability, %Source{} = source) when availability in [nil, "public", "unlisted"],
    do: decide(source.download_public_videos, "policy_public")

  def for_availability(availability, %Source{} = source) when availability in @members_availability,
    do: decide(source.download_members_videos, "policy_members")

  def for_availability(_other, %Source{}), do: {true, "policy_other"}

  @doc """
  The same answer as attributes for a media item, to save along with the rest of it.

  Returns %{prevent_download: boolean(), download_prevented_reason: binary() | nil}
  """
  def attrs(availability, %Source{} = source) do
    {prevent, reason} = for_availability(availability, source)

    %{prevent_download: prevent, download_prevented_reason: reason}
  end

  @doc """
  Applies the switches to the videos a source already has, after one of them changed.

  Only touches videos that aren't downloaded: a video that's already on disk stays there, and
  one that was turned off by hand, removed or failed for good stays off.

  Returns :ok
  """
  def reapply(%Source{} = source) do
    reapply_group(source, public_items(), for_availability("public", source))
    reapply_group(source, members_items(), for_availability("subscriber_only", source))

    :ok
  end

  defp decide(true, _reason), do: {false, nil}
  defp decide(_, reason), do: {true, reason}

  defp reapply_group(source, group, {false, nil}) do
    source
    |> not_downloaded()
    |> where(^group)
    |> where([mi], mi.download_prevented_reason in @switch_reasons)
    |> Repo.update_all(set: [prevent_download: false, download_prevented_reason: nil])
  end

  defp reapply_group(source, group, {true, reason}) do
    {_count, blocked} =
      source
      |> not_downloaded()
      |> where(^group)
      |> where([mi], mi.prevent_download == false)
      |> select([mi], struct(mi, [:id]))
      |> Repo.update_all(set: [prevent_download: true, download_prevented_reason: reason])

    Enum.each(blocked, &Tasks.delete_pending_tasks_for/1)
  end

  defp not_downloaded(source) do
    from(mi in MediaItem, where: mi.source_id == ^source.id and is_nil(mi.media_filepath))
  end

  defp public_items, do: dynamic([mi], is_nil(mi.availability) or mi.availability in ["public", "unlisted"])
  defp members_items, do: dynamic([mi], mi.availability in @members_availability)
end
