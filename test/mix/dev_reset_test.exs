defmodule Mix.Tasks.Dev.ResetTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Dev.Reset

  @tag :tmp_dir
  test "sets everything aside, and puts it back", %{tmp_dir: dir} do
    paths = %{
      database: dir <> "/dev.db",
      apps: dir <> "/apps",
      backups: dir <> "/backups",
      aside: dir <> "/before"
    }

    assert {:error, "There is nothing to restore" <> _} = Reset.restore(paths)

    File.write!(paths.database, "old")
    File.write!(paths.database <> "-wal", "old changes")
    File.mkdir_p!(paths.apps <> "/mine")
    File.write!(paths.apps <> "/mine/app.yml", "")
    File.write!(paths.apps <> "/.seed", "secret")

    assert Reset.set_aside(paths) == :ok
    assert File.ls!(dir) == ["before"]
    # That would mix it with the new one
    assert {:error, _} = Reset.set_aside(paths)

    File.write!(paths.database, "new")
    File.write!(paths.database <> "-shm", "new")
    File.mkdir_p!(paths.apps <> "/test")
    File.write!(paths.apps <> "/test/app.yml", "")
    assert {:error, "Uninstall these apps first" <> _ = message} = Reset.restore(paths)
    assert message =~ "test"
    assert File.read!(paths.database) == "new"

    File.rm_rf!(paths.apps <> "/test")
    assert Reset.restore(paths) == :ok
    assert Enum.sort(File.ls!(dir)) == ["apps", "dev.db", "dev.db-wal"]
    assert File.read!(paths.database) == "old"
    assert File.read!(paths.apps <> "/.seed") == "secret"
    assert File.exists?(paths.apps <> "/mine/app.yml")
  end
end
