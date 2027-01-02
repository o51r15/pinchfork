defmodule Pinchflat.EnvTest do
  use ExUnit.Case, async: false

  alias Pinchflat.Env

  @names ~w(PF_TEST LOG_LEVEL DATABASE_URL DB_PASSWORD DB_HOST DB_PORT DB_USER DB_NAME SECRET_KEY_BASE ALL_IN_ONE)

  setup do
    before = Map.new(@names, &{&1, System.get_env(&1)})
    Enum.each(@names, &System.delete_env/1)

    on_exit(fn ->
      Enum.each(before, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end)
  end

  defp set(name, value), do: System.put_env(name, value)

  test "ALL_IN_ONE is off unless it's turned on" do
    refute Env.all_in_one?()

    for value <- ["", " ", "false", "0"] do
      set("ALL_IN_ONE", value)
      refute Env.all_in_one?()
    end

    set("ALL_IN_ONE", "true")
    assert Env.all_in_one?()
  end

  test "a blank variable is the same as none" do
    for value <- ["", "  "] do
      set("PF_TEST", value)
      set("LOG_LEVEL", value)

      assert Env.get("PF_TEST", "default") == "default"
      assert Env.positive_integer("PF_TEST", 10) == 10
      refute Env.on?("PF_TEST")
      assert Env.log_level() == :info
    end
  end

  test "false, no, off and 0 turn things off, anything else turns them on" do
    for value <- ~w(false FALSE no off 0) do
      set("PF_TEST", value)
      refute Env.on?("PF_TEST")
    end

    for value <- ~w(true yes 1 on) do
      set("PF_TEST", value)
      assert Env.on?("PF_TEST")
    end
  end

  test "a value that can't work names the setting and what to do" do
    for value <- ~w(ten 0 -1 1.5) do
      set("PF_TEST", value)
      error = assert_raise Env.Error, fn -> Env.positive_integer("PF_TEST", 10) end
      assert error.message =~ ~s(PF_TEST is set to "#{value}")
      assert error.message =~ "leave it empty to use 10"
    end

    set("LOG_LEVEL", "loud")
    assert_raise Env.Error, ~r/has to be info or debug/, &Env.log_level/0
  end

  test "listens everywhere, unless LISTEN_ADDRESS says otherwise" do
    assert Env.listen_address(false) == {0, 0, 0, 0}
    assert Env.listen_address(true) == {0, 0, 0, 0, 0, 0, 0, 0}

    set("LISTEN_ADDRESS", "127.0.0.1")
    assert Env.listen_address(false) == {127, 0, 0, 1}

    set("LISTEN_ADDRESS", "localhost")
    assert_raise Env.Error, ~r/has to be an IP address/, fn -> Env.listen_address(false) end
  end

  test "unwraps what pinchfork-host.exe wrapped for Erlang" do
    set("MEDIA_PATH", "pinchfork-base64:" <> Base.encode64("C:/Videos 🎬"))
    assert Env.path("MEDIA_PATH") == "C:/Videos 🎬"
  end

  describe "the database" do
    test "works with any password, in either form" do
      for password <- ["p@ss", "my#pass1", "a/b1", "50%off", "cash$money", "a:b?c&d=e", "with space", "é漢"] do
        set("DATABASE_URL", "ecto://pinchflat:#{password}@pinchfork-db/pinchflat")
        assert %{pass: ^password, host: "pinchfork-db", port: 5432, db: "pinchflat"} = Env.database()
        assert Ecto.Repo.Supervisor.parse_url(Env.database_url())[:password] == password

        System.delete_env("DATABASE_URL")
        set("DB_PASSWORD", password)
        assert %{pass: ^password, host: "pinchfork-db", user: "pinchflat", db: "pinchflat"} = Env.database()
        assert Ecto.Repo.Supervisor.parse_url(Env.database_url())[:password] == password
        System.delete_env("DB_PASSWORD")
      end
    end

    test "a password that was already escaped keeps working" do
      set("DATABASE_URL", "ecto://me:p%23a%2Fss@db.example:5433/pf?ssl=true")

      assert Env.database() == %{
               host: "db.example",
               port: 5433,
               user: "me",
               pass: "p#a/ss",
               db: "pf",
               query: "ssl=true"
             }

      assert Env.database_url() == "ecto://me:p%23a%2Fss@db.example:5433/pf?ssl=true"
    end

    test "says what's missing" do
      assert_raise Env.Error, ~r/Set DB_PASSWORD/, &Env.database/0

      set("DATABASE_URL", "pinchfork-db")
      assert_raise Env.Error, ~r/isn't written the way/, &Env.database/0
    end
  end

  describe "secret_key_base/1" do
    @describetag :tmp_dir

    test "makes one per install and keeps it", %{tmp_dir: tmp_dir} do
      secret = Env.secret_key_base(tmp_dir)

      assert byte_size(secret) >= 64
      assert Env.secret_key_base(tmp_dir) == secret
      assert Env.secret_key_base(Path.join(tmp_dir, "another")) != secret
    end

    @tag :linux
    test "only the user it runs as can read it", %{tmp_dir: tmp_dir} do
      Env.secret_key_base(tmp_dir)

      assert Bitwise.band(File.stat!(Path.join(tmp_dir, "secret_key")).mode, 0o777) == 0o600
    end

    test "uses the variable if it's set, and stretches a short one", %{tmp_dir: tmp_dir} do
      long = String.duplicate("a", 64)
      set("SECRET_KEY_BASE", long)
      assert Env.secret_key_base(tmp_dir) == long

      set("SECRET_KEY_BASE", "short")
      assert byte_size(Env.secret_key_base(tmp_dir)) >= 64
      refute File.exists?(Path.join(tmp_dir, "secret_key"))
    end
  end
end
