defmodule Pinchflat.FastIndexing.FailedLookup do
  @moduledoc """
  A video Fast Indexing found but couldn't look up, and when to try it again.

  A channel's feed lists its newest videos whether they can be watched or not: one that premieres
  next week, or one that's blocked in this country. Asking YouTube about those every 10 minutes
  gets nowhere and looks like a robot.
  """

  use Ecto.Schema

  import Ecto.Query, warn: false

  alias __MODULE__
  alias Pinchflat.Repo
  alias Pinchflat.Sources.Source

  @minute 60
  @hour 60 * @minute
  @day 24 * @hour

  schema "failed_lookups" do
    field :media_id, :string
    field :reason, :string
    field :attempts, :integer, default: 1
    field :retry_at, :utc_datetime

    belongs_to :source, Source

    timestamps(type: :utc_datetime)
  end

  @doc """
  The ids of a source's videos that aren't due for another try yet.

  Returns [binary()]
  """
  def waiting_media_ids(%Source{} = source) do
    Repo.all(
      from(f in FailedLookup,
        where: f.source_id == ^source.id and f.retry_at > ^DateTime.utc_now(),
        select: f.media_id
      )
    )
  end

  @doc """
  Remembers a failure and decides when to try again: a premiere when it starts, a video that
  can't be watched less and less often, and anything else (a network problem, say) soon.

  Returns %FailedLookup{}
  """
  def record(%Source{} = source, media_id, message) do
    existing = Repo.get_by(FailedLookup, source_id: source.id, media_id: media_id)
    attempts = if existing, do: existing.attempts + 1, else: 1
    retry_at = DateTime.utc_now() |> DateTime.add(retry_in(message, attempts)) |> DateTime.truncate(:second)

    (existing || %FailedLookup{source_id: source.id, media_id: media_id})
    |> Ecto.Changeset.change(attempts: attempts, retry_at: retry_at, reason: String.slice(message, 0, 1000))
    |> Repo.insert_or_update!(
      on_conflict: {:replace, [:attempts, :retry_at, :reason, :updated_at]},
      conflict_target: [:source_id, :media_id]
    )
  end

  @doc """
  Forgets a failure, once the video could be looked up.
  """
  def clear(%Source{} = source, media_id) do
    Repo.delete_all(from(f in FailedLookup, where: f.source_id == ^source.id and f.media_id == ^media_id))
    :ok
  end

  @doc """
  Forgets failures that nothing has asked about in a while: the video left the channel's feed.

  Returns the number forgotten :: integer()
  """
  def forget_old do
    cutoff = DateTime.add(DateTime.utc_now(), -30 * @day)
    {count, _} = Repo.delete_all(from(f in FailedLookup, where: f.retry_at < ^cutoff))

    count
  end

  @doc """
  Whether a message is about the video itself, rather than something going wrong here.

  Returns boolean()
  """
  def expected?(message), do: starts_in(message) != nil or unwatchable?(message)

  @doc false
  def retry_in(message, attempts) do
    cond do
      # "in 3 days" is rounded, so look again within a day, and a little after it should start
      seconds = starts_in(message) -> min(seconds + 5 * @minute, @day)
      unwatchable?(message) -> Enum.at([6 * @hour, @day, 3 * @day], attempts - 1, 7 * @day)
      true -> min(10 * @minute * 2 ** min(attempts - 1, 10), @day)
    end
  end

  # "Premieres in 3 hours", "This live event will begin in 2 days", "... in a few moments"
  defp starts_in(message) do
    case Regex.run(~r/(?:premieres|begin|starts?) in (?:(\d+) (minute|hour|day)|a few moments)/i, message) do
      [_, number, "minute"] -> String.to_integer(number) * @minute
      [_, number, "hour"] -> String.to_integer(number) * @hour
      [_, number, "day"] -> String.to_integer(number) * @day
      [_] -> 5 * @minute
      _ -> if message =~ ~r/premieres? (will begin )?shortly|waiting for/i, do: 5 * @minute
    end
  end

  defp unwatchable?(message) do
    message =~
      ~r/not available|unavailable|not made this video available|private video|has been removed|members|confirm your age|age-restricted|requires payment|offline/i
  end
end
