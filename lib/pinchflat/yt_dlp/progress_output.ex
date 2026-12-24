defmodule Pinchflat.YtDlp.ProgressOutput do
  @moduledoc """
  Collects a yt-dlp run's output like a plain string would, except for the progress lines: those
  go to a function as they come in, and stay out of the output (and so out of the logs).

  For use as the `into:` of `System.cmd/3`.
  """

  @marker "pinchfork-progress:"

  defstruct [:on_progress, output: [], unfinished: ""]

  def new(on_progress) when is_function(on_progress, 1), do: %__MODULE__{on_progress: on_progress}

  @doc """
  The yt-dlp options that make it write the lines this module looks for.
  """
  def options do
    [:progress, :newline, progress_template: "download:#{@marker}%(progress._percent_str)s"]
  end

  def add(%__MODULE__{} = state, chunk) do
    {lines, [unfinished]} = (state.unfinished <> chunk) |> String.split("\n") |> Enum.split(-1)
    kept = Enum.reject(lines, &progress_line?(state, &1))

    %{state | unfinished: unfinished, output: [state.output | Enum.map(kept, &[&1, "\n"])]}
  end

  def result(%__MODULE__{} = state) do
    unfinished = if progress_line?(state, state.unfinished), do: "", else: state.unfinished

    IO.iodata_to_binary([state.output, unfinished])
  end

  defp progress_line?(state, line) do
    case String.split(line, @marker, parts: 2) do
      [_, value] ->
        with {percent, _} <- value |> String.trim() |> Float.parse(), do: state.on_progress.(percent)
        true

      _ ->
        false
    end
  end

  defimpl Collectable do
    alias Pinchflat.YtDlp.ProgressOutput

    def into(initial) do
      {initial,
       fn
         state, {:cont, chunk} -> ProgressOutput.add(state, chunk)
         state, :done -> ProgressOutput.result(state)
         _state, :halt -> :ok
       end}
    end
  end
end
