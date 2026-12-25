defmodule Pinchflat.Utils.OutsideContainerTest do
  use ExUnit.Case, async: true

  alias Pinchflat.Utils.FilesystemUtils

  @moduletag :tmp_dir
  @moduletag :linux

  @mountinfo """
  1 0 0:50 / / rw,relatime - overlay overlay rw
  2 1 8:1 /srv/media /downloads rw,relatime - ext4 /dev/sda1 rw
  3 1 8:1 /srv/my\\040config /config rw,relatime - ext4 /dev/sda1 rw
  """

  setup %{tmp_dir: tmp_dir} do
    mountinfo = Path.join(tmp_dir, "mountinfo")
    marker = Path.join(tmp_dir, ".dockerenv")
    File.write!(mountinfo, @mountinfo)
    File.write!(marker, "")

    %{check: &FilesystemUtils.outside_container?(&1, mountinfo, marker), mountinfo: mountinfo}
  end

  test "a mounted folder, and anything in it, is outside", %{check: check} do
    assert check.("/downloads")
    assert check.("/downloads/")
    assert check.("/config/extras")
  end

  test "a folder that isn't mounted is inside the container", %{check: check} do
    assert check.("/backups") == false
    # Not fooled by a mount that starts with the same letters
    assert check.("/downloads-staging") == false
  end

  test "can't tell when it isn't running in a container", %{mountinfo: mountinfo} do
    assert FilesystemUtils.outside_container?("/downloads", mountinfo, "/no/such/marker") == nil
  end
end
