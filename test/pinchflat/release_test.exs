defmodule Pinchflat.ReleaseTest do
  use ExUnit.Case, async: true

  alias Pinchflat.Release

  # The database the tests themselves run on
  defp database do
    config = Pinchflat.Repo.config()

    %{
      host: config[:hostname],
      port: config[:port] || 5432,
      user: config[:username],
      pass: config[:password],
      db: config[:database]
    }
  end

  if System.find_executable("psql") do
    test "says nothing when the database works" do
      assert Release.database_problem(database()) == nil
    end

    test "says which database is missing" do
      assert {:stop, message} = Release.database_problem(%{database() | db: "nope"})
      assert message =~ ~s(no database called "nope")
    end

    test "waits for a database that isn't there yet" do
      assert {:wait, message} = Release.database_problem(%{database() | host: "no-such-host.invalid"})
      assert message =~ ~s(no database server called "no-such-host.invalid")

      assert {:wait, message} = Release.database_problem(%{database() | host: "127.0.0.1", port: 1})
      assert message =~ "isn't answering"
    end

    test "says when the password is wrong" do
      assert {:stop, message} = Release.database_problem(%{database() | host: "127.0.0.1", pass: "wrong"})
      assert message =~ "didn't accept the password"
    end
  end
end
