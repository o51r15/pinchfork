defmodule Pinchflat.YtDlp.CookieExtension do
  @moduledoc """
  Packs the browser extension for Auto import (priv/extension/chrome) for one Pinchfork: with its
  address and key inside, and only allowed to reach YouTube and that address.
  """

  @folder "pinchfork-cookies"

  @doc """
  The version that comes with this Pinchfork.
  """
  def version, do: manifest()["version"]

  @doc """
  Builds the zip. `address` is how the browser reaches Pinchfork, like http://192.168.1.5:8945

  Returns {:ok, binary()} | {:error, any()}
  """
  def build_zip(address, key) do
    files =
      for path <- Path.wildcard(Path.join(source_dir(), "*")), Path.basename(path) != "manifest.json" do
        {Path.basename(path), File.read!(path)}
      end

    files = [
      {"manifest.json", encode(manifest_for(address))},
      {"config.json", encode(%{address: address, key: key})} | files
    ]

    entries = Enum.map(files, fn {name, contents} -> {String.to_charlist("#{@folder}/#{name}"), contents} end)

    with {:ok, {_name, zip}} <- :zip.create(~c"#{@folder}.zip", entries, [:memory]), do: {:ok, zip}
  end

  # Without a port, a pattern is for every port of that address
  defp manifest_for(address) do
    uri = URI.parse(address)
    host = if String.contains?(uri.host, ":"), do: "[#{uri.host}]", else: uri.host
    pattern = "#{uri.scheme}://#{host}/*"

    manifest()
    |> Map.update!("host_permissions", &(&1 ++ [pattern]))
    |> Map.update!("content_scripts", fn [script] -> [Map.put(script, "matches", [pattern])] end)
  end

  defp manifest do
    source_dir() |> Path.join("manifest.json") |> File.read!() |> Phoenix.json_library().decode!()
  end

  defp encode(data), do: Phoenix.json_library().encode!(data)

  defp source_dir, do: Application.app_dir(:pinchflat, "priv/extension/chrome")
end
