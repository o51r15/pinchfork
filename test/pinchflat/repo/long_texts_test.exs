defmodule Pinchflat.Repo.LongTextsTest do
  use Pinchflat.DataCase

  import Pinchflat.MediaFixtures
  import Pinchflat.ProfilesFixtures

  alias Pinchflat.Media
  alias Pinchflat.Profiles
  alias Pinchflat.Settings

  @long String.duplicate("a long name é ", 50)

  test "a video can be found by its new title" do
    media_item = media_item_fixture(%{title: "Something"})
    {:ok, _} = Media.update_media_item(media_item, %{title: "Zebra crossing"})

    assert [%{title: "Zebra crossing"}] = Media.search("zebra")
    assert [] = Media.search("something")
  end

  test "paths, titles, templates and keys can be longer than 255 characters" do
    path = "/downloads/" <> @long <> ".mp4"

    media_item = media_item_fixture()
    attrs = %{title: @long, media_filepath: path, subtitle_filepaths: [["en", path]]}
    assert {:ok, media_item} = Media.update_media_item(media_item, attrs)
    assert %{media_filepath: ^path, subtitle_filepaths: [["en", ^path]]} = Repo.reload(media_item)

    template = @long <> "{{ title }}.{{ ext }}"
    assert {:ok, profile} = Profiles.update_media_profile(media_profile_fixture(), %{output_path_template: template})
    assert Repo.reload(profile).output_path_template == template

    assert {:ok, _} = Settings.set(youtube_api_key: @long)
    assert Settings.get!(:youtube_api_key) == @long
  end
end
