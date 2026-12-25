defmodule Pinchflat.Utils.CliUtilsTest do
  use Pinchflat.DataCase

  alias Pinchflat.Utils.CliUtils

  describe "wrap_cmd/3" do
    test "delegates to System.cmd/3" do
      assert {output, 0} = CliUtils.wrap_cmd(mock_executable("repeater"), ["output"])
      assert output == "output\n"
    end

    test "sets the current directory to the tmp dir" do
      assert {output, 0} = CliUtils.wrap_cmd(mock_executable("cwd"), [])

      assert output |> String.trim() |> Path.expand() ==
               Path.expand(Application.get_env(:pinchflat, :tmpfile_directory))
    end

    test "passes the exit code on" do
      for code <- [0, 1, 2, 101] do
        assert {_, ^code} = CliUtils.wrap_cmd(mock_executable("exit_code"), [to_string(code)])
      end
    end

    test "gives a shell's exit code when the program isn't there" do
      assert {_, 127} = CliUtils.wrap_cmd("/no/such/program", [])
      assert {_, 127} = CliUtils.wrap_cmd(nil, [])
    end

    test "passes arguments on exactly as they are" do
      args = [
        "plain",
        "",
        "with spaces",
        ~S("quoted"),
        ~S(say "hi" twice),
        "C:\\folder with space\\",
        "ends in two \\\\",
        ~S(quote after a backslash \"),
        ~S(two backslashes and a quote \\" more),
        ~S({"title":"a \"b\" c","path":"C:\\x\\"}),
        "%(title)s [%(id)s].%(ext)s",
        "%PATH% ^& | < > ; ' ` $HOME *.txt ?",
        "日本語のタイトル",
        "emoji 🎬 👩‍👩‍👧",
        "naïve café",
        "tab\tand\nnewline"
      ]

      assert {output, 0} = CliUtils.wrap_cmd(mock_executable("args"), args)
      assert output |> String.split("\0") |> Enum.drop(-1) == args
    end

    @tag :tmp_dir
    test "stops the program and everything it started when the caller is gone", %{tmp_dir: tmp_dir} do
      caller = spawn(fn -> CliUtils.wrap_cmd(mock_executable("family"), [tmp_dir]) end)

      assert eventually(fn -> Enum.all?(sizes(tmp_dir), &(&1 > 0)) end)

      Process.exit(caller, :kill)
      # Killing isn't instant, so give it a moment. After that, nobody writes anymore.
      Process.sleep(1_000)
      sizes = sizes(tmp_dir)
      Process.sleep(500)

      assert sizes(tmp_dir) == sizes
    end
  end

  # The program, its child and its grandchild each write to their own file for as long as they live
  defp sizes(dir) do
    for generation <- ~w(1 2 3) do
      case File.stat(Path.join(dir, generation)) do
        {:ok, %{size: size}} -> size
        _ -> 0
      end
    end
  end

  defp eventually(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(100) && eventually(fun, tries - 1)
    end
  end

  describe "parse_options/1" do
    test "it converts symbol k-v arg keys to kebab case" do
      assert ["--buffer-size", "1024"] = CliUtils.parse_options(buffer_size: 1024)
    end

    test "it keeps string k-v arg keys untouched" do
      assert ["--under_score", "1024"] = CliUtils.parse_options({"--under_score", 1024})
    end

    test "it converts symbol arg keys to kebab case" do
      assert ["--ignore-errors"] = CliUtils.parse_options(:ignore_errors)
    end

    test "it keeps string arg keys untouched" do
      assert ["-v"] = CliUtils.parse_options("-v")
    end
  end
end
