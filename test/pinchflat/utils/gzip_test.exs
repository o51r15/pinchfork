defmodule Pinchflat.Utils.GzipTest do
  use ExUnit.Case, async: true

  alias Pinchflat.Utils.Gzip

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    # A few chunks long, and not too easy to compress
    contents = for n <- 1..200_000, into: "", do: "#{n * 7919} line\n"
    File.write!(Path.join(tmp_dir, "a.sql"), contents)

    %{path: &Path.join(tmp_dir, &1), contents: contents}
  end

  test "what's compressed is a normal gzip file, and unpacks to the same", %{path: path, contents: contents} do
    assert :ok = Gzip.compress(path.("a.sql"), path.("a.sql.gz"))
    assert path.("a.sql.gz") |> File.read!() |> :zlib.gunzip() == contents
    assert File.stat!(path.("a.sql.gz")).size < div(byte_size(contents), 2)

    assert :ok = Gzip.decompress(path.("a.sql.gz"), path.("b.sql"))
    assert File.read!(path.("b.sql")) == contents
  end

  test "a file that's cut short or damaged is an error", %{path: path, contents: contents} do
    gz = :zlib.gzip(contents)
    File.write!(path.("cut.gz"), binary_part(gz, 0, byte_size(gz) - 2_000))
    File.write!(path.("bad.gz"), binary_part(gz, 0, 5_000) <> "oops" <> binary_part(gz, 5_004, byte_size(gz) - 5_004))

    assert {:error, _} = Gzip.decompress(path.("cut.gz"), path.("b.sql"))
    assert {:error, _} = Gzip.decompress(path.("bad.gz"), path.("b.sql"))
  end

  test "says so when a file can't be read or written", %{path: path} do
    assert {:error, "no such file or directory"} = Gzip.compress(path.("none"), path.("a.gz"))
    assert {:error, "no such file or directory"} = Gzip.compress(path.("a.sql"), path.("no/such/folder.gz"))
  end
end
