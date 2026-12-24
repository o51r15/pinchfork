defmodule Pinchflat.Downloading.Progress do
  @moduledoc """
  How far the running downloads are, for the pages that show them. Kept in memory only.
  """

  @table __MODULE__
  @topic "download:progress"

  @doc """
  Creates the table. Belongs in the application's start, so the table lives as long as it does.
  """
  def init do
    if :ets.whereis(@table) == :undefined, do: :ets.new(@table, [:named_table, :public, :set])

    :ok
  end

  def subscribe, do: PinchflatWeb.Endpoint.subscribe(@topic)

  @doc """
  Notes how far a download is. A video and its sound are two files that each go from 0 to 100,
  so the number never goes back: after the first file it stays at 100 until everything is done.
  """
  def update(media_item_id, percent) when is_number(percent) do
    percent = percent |> trunc() |> max(0) |> min(100)

    case get(media_item_id) do
      previous when is_integer(previous) and previous >= percent ->
        :ok

      _ ->
        :ets.insert(@table, {media_item_id, percent})
        broadcast(media_item_id, percent)
    end
  end

  @doc """
  Forgets a download, because it's done or about to start again.
  """
  def clear(media_item_id) do
    :ets.delete(@table, media_item_id)
    :ok
  end

  @doc """
  Returns the percentage :: integer() | nil
  """
  def get(media_item_id) do
    case :ets.lookup(@table, media_item_id) do
      [{_, percent}] -> percent
      [] -> nil
    end
  end

  @doc """
  Returns %{media_item_id => percentage}
  """
  def all, do: @table |> :ets.tab2list() |> Map.new()

  @doc """
  Words for a running download, from its percentage.
  """
  def text(nil), do: "Starting"
  def text(100), do: "Finishing"
  def text(percent), do: "#{percent}%"

  defp broadcast(media_item_id, percent) do
    PinchflatWeb.Endpoint.broadcast(@topic, "progress", %{media_item_id: media_item_id, percent: percent})
    :ok
  end
end
