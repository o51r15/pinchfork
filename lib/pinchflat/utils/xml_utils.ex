defmodule Pinchflat.Utils.XmlUtils do
  @moduledoc """
  Utility methods for working with XML documents
  """

  @doc """
  Escapes invalid XML characters in a string, and leaves out the ones XML can't contain at all
  (control characters, which do turn up in video titles). One of those makes the whole
  document unreadable.

  Returns binary()
  """
  def safe(value) do
    value
    |> to_string()
    |> String.replace_invalid("")
    |> String.replace(~r/[^\x{9}\x{A}\x{D}\x{20}-\x{D7FF}\x{E000}-\x{FFFD}\x{10000}-\x{10FFFF}]/u, "")
    |> Phoenix.HTML.html_escape()
    |> Phoenix.HTML.safe_to_string()
  end
end
