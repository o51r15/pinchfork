defmodule Pinchflat.YtDlp.ProgressOutputTest do
  use ExUnit.Case, async: true

  alias Pinchflat.Downloading.Progress
  alias Pinchflat.YtDlp.ProgressOutput

  defp collect(chunks) do
    me = self()
    Enum.into(chunks, ProgressOutput.new(&send(me, {:progress, &1})))
  end

  test "reports the progress and keeps it out of the output" do
    output = collect(["WARNING: a\npinchfork-prog", "ress:   4.5%\npinchfork-progress:100.0%\nERR", "OR: b"])

    assert output == "WARNING: a\nERROR: b"
    assert_received {:progress, 4.5}
    assert_received {:progress, 100.0}
  end

  test "copes with a percentage that isn't known" do
    assert collect(["pinchfork-progress:  N/A%\n", "pinchfork-progress:50%"]) == ""
    assert_received {:progress, 50.0}
    refute_received {:progress, _}
  end

  test "progress only goes forward until it's cleared" do
    id = System.unique_integer([:positive])

    Progress.update(id, 80.9)
    Progress.update(id, 3.0)
    assert Progress.get(id) == 80

    Progress.clear(id)
    assert Progress.get(id) == nil
    Progress.update(id, 3.0)
    assert Progress.get(id) == 3
    Progress.clear(id)
  end
end
