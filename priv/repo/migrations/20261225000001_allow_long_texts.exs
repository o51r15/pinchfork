defmodule Pinchflat.Repo.Migrations.AllowLongTexts do
  use Ecto.Migration

  # Ecto's :string is at most 255 characters in PostgreSQL. SQLite, where these columns come from,
  # never cared. Saving a longer path, title or list of API keys failed, and so did that download.
  # PostgreSQL doesn't rewrite the tables for this, so it's quick however big they are.
  @columns [
    media_items:
      ~w(title original_url media_filepath predicted_media_filepath thumbnail_filepath metadata_filepath
      nfo_filepath),
    media_metadata: ~w(metadata_filepath thumbnail_filepath),
    media_profiles: ~w(name output_path_template sub_langs audio_track),
    source_metadata: ~w(metadata_filepath banner_filepath fanart_filepath poster_filepath),
    sources:
      ~w(custom_name collection_name series_directory nfo_filepath banner_filepath fanart_filepath
      poster_filepath custom_poster_filepath),
    settings: ~w(apprise_server youtube_api_key apprise_version yt_dlp_version)
  ]

  @lists [
    media_items: ~w(subtitle_filepaths),
    settings: ~w(discovery_disabled_clusters health_problems)
  ]

  def up do
    # PostgreSQL won't touch title while this one mentions it. It's put back as it was, from
    # 20260608000001_switch_fts_to_simple_and_guard_trigger.exs
    execute("DROP TRIGGER IF EXISTS media_items_search_vector_update ON media_items")

    for {type, tables} <- [{"text", @columns}, {"text[]", @lists}], {table, columns} <- tables do
      execute(
        "ALTER TABLE #{table} " <>
          Enum.map_join(columns, ", ", &"ALTER COLUMN #{&1} TYPE #{type}")
      )
    end

    execute("""
      CREATE TRIGGER media_items_search_vector_update
      BEFORE UPDATE ON media_items
      FOR EACH ROW
      WHEN (OLD.title IS DISTINCT FROM NEW.title OR OLD.description IS DISTINCT FROM NEW.description)
      EXECUTE FUNCTION media_items_search_vector_trigger()
    """)
  end

  # Going back would cut off what's longer. The older version works with these columns as they are.
  def down, do: :ok
end
