# Compares a Windows test run with the failures that are still expected there.
#
#   elixir tooling/windows/check_tests.exs path/to/test.log

[log_path] = System.argv()
log = File.read!(log_path)

unless log =~ ~r/^\d+ tests, \d+ failures?/m do
  IO.puts("The test run didn't finish.")
  System.halt(1)
end

failed = Regex.scan(~r/^\s+\d+\) (test .+?)\r?$/m, log, capture: :all_but_first) |> List.flatten() |> MapSet.new()

known =
  Path.join(__DIR__, "known_failures.txt")
  |> File.stream!()
  |> Stream.map(&String.trim/1)
  |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
  |> MapSet.new()

new = MapSet.difference(failed, known)
fixed = MapSet.difference(known, failed)

for name <- new, do: IO.puts("Fails, but isn't a known failure: #{name}")
for name <- fixed, do: IO.puts("Passes now, so take it off known_failures.txt: #{name}")

IO.puts("#{MapSet.size(failed)} failed, #{MapSet.size(known)} expected.")
if MapSet.size(new) + MapSet.size(fixed) > 0, do: System.halt(1)
