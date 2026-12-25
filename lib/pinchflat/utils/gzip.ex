defmodule Pinchflat.Utils.Gzip do
  @moduledoc """
  Compresses and unpacks files piece by piece, so a big one doesn't end up in memory.
  """

  @chunk_size 1_048_576
  @four_bytes 4_294_967_296

  @doc """
  Writes a compressed copy of `source` to `destination`, and reads it back to be sure it's all
  there: the last piece is only written on closing the file, where a full disk goes unnoticed.

  Returns :ok | {:error, binary()}
  """
  def compress(source, destination) do
    with :ok <- copy(source, [], destination, [:compressed]) do
      if unpacked_size(destination) == File.stat!(source).size,
        do: :ok,
        else: {:error, "the compressed file isn't complete, is the disk full?"}
    end
  end

  @doc """
  Unpacks `source` to `destination`. A damaged file is an error, also when only its end is
  missing.

  Returns :ok | {:error, binary()}
  """
  def decompress(source, destination) do
    with :ok <- copy(source, [:compressed], destination, []) do
      if recorded_size(source) == rem(File.stat!(destination).size, @four_bytes),
        do: :ok,
        else: {:error, "the file isn't complete"}
    end
  end

  # Erlang reads a file that's cut short without complaining. The last four bytes of a gzip file
  # are the size of what's in it.
  defp recorded_size(path) do
    File.open!(path, [:read, :raw, :binary], fn file ->
      case :file.pread(file, max(File.stat!(path).size - 4, 0), 4) do
        {:ok, <<size::little-32>>} -> size
        _ -> nil
      end
    end)
  end

  defp copy(source, read_modes, destination, write_modes) do
    result =
      File.open(source, [:read, :raw, :binary] ++ read_modes, fn input ->
        File.open(destination, [:write, :raw, :binary] ++ write_modes, fn output -> pump(input, output) end)
      end)

    case result do
      {:ok, {:ok, :ok}} -> :ok
      {:ok, {:ok, {:error, reason}}} -> {:error, explain(reason)}
      {:ok, {:error, reason}} -> {:error, explain(reason)}
      {:error, reason} -> {:error, explain(reason)}
    end
  end

  defp unpacked_size(path) do
    result = File.open(path, [:read, :raw, :binary, :compressed], &count(&1, 0))
    with {:ok, size} <- result, do: size
  end

  defp count(input, size) do
    case :file.read(input, @chunk_size) do
      {:ok, data} -> count(input, size + byte_size(data))
      :eof -> size
      error -> error
    end
  end

  defp pump(input, output) do
    case :file.read(input, @chunk_size) do
      {:ok, data} -> with :ok <- :file.write(output, data), do: pump(input, output)
      :eof -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp explain(reason) when is_atom(reason), do: reason |> :file.format_error() |> to_string()
  defp explain(_reason), do: "the file is damaged"
end
