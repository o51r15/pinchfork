defmodule Pinchflat.Utils.StringUtilsTest do
  use Pinchflat.DataCase

  alias Pinchflat.Utils.StringUtils

  describe "to_kebab_case/1" do
    test "converts a space-delimited string to kebab-case" do
      assert StringUtils.to_kebab_case("hello world") == "hello-world"
    end

    test "converts an underscore-delimited string to kebab-case" do
      assert StringUtils.to_kebab_case("hello_world") == "hello-world"
    end
  end

  describe "random_string/1" do
    test "generates a random string" do
      assert is_binary(StringUtils.random_string())
      assert StringUtils.random_string() != StringUtils.random_string()
    end

    test "has a defined default length" do
      assert String.length(StringUtils.random_string()) == 32
    end

    test "can generate a string of a given length" do
      assert String.length(StringUtils.random_string(64)) == 64
    end
  end

  describe "double_brace/1" do
    test "wraps a string in double braces" do
      assert StringUtils.double_brace("hello") == "{{ hello }}"
    end
  end

  describe "display_title/1" do
    test "returns a readable title as it is" do
      assert StringUtils.display_title("Hello world") == "Hello world"
      assert StringUtils.display_title("  padded ") == "  padded "
      assert StringUtils.display_title("한국어 제목") == "한국어 제목"
      assert StringUtils.display_title("👨‍👩‍👧") == "👨‍👩‍👧"
    end

    test "says (no title) for a missing or empty title" do
      assert StringUtils.display_title(nil) == "(no title)"
      assert StringUtils.display_title("") == "(no title)"
      assert StringUtils.display_title("   ") == "(no title)"
    end

    test "says (no title) for a title made of invisible characters only" do
      # Hangul filler, zero-width space, braille blank, word joiner, no-break space
      for invisible <- ["\u3164", "\u200B", "\u2800", "\u2060", "\u00A0", "\u3164 \u200B\u3164"] do
        assert StringUtils.display_title(invisible) == "(no title)"
      end
    end
  end

  describe "wrap_string/1" do
    test "returns strings as-is" do
      assert StringUtils.wrap_string("hello") == "hello"
    end

    test "returns other values as inspected strings" do
      assert StringUtils.wrap_string(1) == "1"
    end
  end
end
