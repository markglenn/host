defmodule Homeyard.FoldersTest do
  use Homeyard.DataCase

  alias Homeyard.Folders

  setup do
    [root] = Application.fetch_env!(:homeyard, Folders)[:roots]
    File.rm_rf!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    for path <- ["Media/Movies", ".ssh"], do: File.mkdir_p!(Path.join(root, path))
    File.write!(Path.join(root, "file"), "")
    %{root: root}
  end

  test "lists folders, without files and hidden folders", %{root: root} do
    assert {:ok, %{folders: [%{path: ^root}], usable: false}} = Folders.list(nil)

    assert {:ok, %{folders: [%{name: "Media"}], usable: false, parent: nil}} = Folders.list(root)

    assert {:ok, %{folders: [%{name: "Movies"}], usable: true, parent: ^root}} =
             Folders.list(Path.join(root, "Media"))
  end

  test "only allows folders inside the roots", %{root: root} do
    media = Path.join(root, "Media")
    assert Folders.validate(media) == {:ok, media}
    assert Folders.validate(media <> "/Movies/..") == {:ok, media}

    # The last one only starts with the same text as the root
    File.mkdir_p!(root <> "_other")
    on_exit(fn -> File.rm_rf!(root <> "_other") end)

    for path <-
          [root, "/", "/etc", "Media", "", root <> "/../..", root <> "/.ssh"] ++
            [root <> "/file", root <> "/missing", root <> "_other", media <> "\0"] do
      assert {:error, message} = Folders.validate(path)
      assert is_binary(message)
    end
  end

  test "follows links before checking them", %{root: root} do
    for {name, target} <- [out: "/etc", in: "Media", hidden: ".ssh", loop: "loop"],
        do: File.ln_s!(target, Path.join(root, "#{name}"))

    assert Folders.validate(Path.join(root, "in")) == {:ok, Path.join(root, "Media")}

    for name <- ~w(out hidden loop),
        do: assert({:error, _} = Folders.validate(root <> "/#{name}"))

    assert {:ok, %{folders: folders}} = Folders.list(root)
    assert Enum.map(folders, & &1.name) == ["in", "Media"]
  end

  test "doesn't allow the folder with the passwords of apps", %{root: root} do
    apps = Application.fetch_env!(:homeyard, Homeyard.Apps)

    Application.put_env(
      :homeyard,
      Homeyard.Apps,
      Keyword.put(apps, :data_dir, Path.join(root, "Media"))
    )

    on_exit(fn -> Application.put_env(:homeyard, Homeyard.Apps, apps) end)

    assert {:error, _} = Folders.validate(Path.join(root, "Media/Movies"))

    # Neither when it is somewhere inside
    Application.put_env(
      :homeyard,
      Homeyard.Apps,
      Keyword.put(apps, :data_dir, root <> "/Media/Movies")
    )

    assert {:error, _} = Folders.validate(Path.join(root, "Media"))
  end

  test "offers nothing until a place is added", %{root: root} do
    config = Application.fetch_env!(:homeyard, Folders)
    on_exit(fn -> Application.put_env(:homeyard, Folders, config) end)
    Application.put_env(:homeyard, Folders, [])

    assert Folders.places() == []
    assert {:ok, %{folders: [], usable: false}} = Folders.list(nil)
    assert {:error, _} = Folders.validate(Path.join(root, "Media"))

    assert Folders.add_place(root) == {:ok, root}
    assert Folders.validate(root) == {:ok, root}
  end

  test "a home folder can be a place, but not be given as a whole" do
    home = System.user_home!()
    assert {:ok, ^home} = Folders.add_place(home)
    assert {:ok, %{usable: false}} = Folders.list(home)
    assert {:error, _} = Folders.validate(home)
    assert {:error, _} = Folders.validate_kept(home)
  end

  test "browses the machine for a place, without the system and hidden folders", %{root: root} do
    assert {:ok, %{path: nil, usable: false, folders: folders}} = Folders.browse(nil)
    refute Enum.any?(folders, &(&1.path in ["/etc", "/usr", "/var", "/proc"]))

    # It is a place already
    assert {:ok, %{usable: false, folders: [%{name: "Media", path: media}]}} =
             Folders.browse(root)

    assert {:ok, %{usable: true, parent: ^root}} = Folders.browse(media)

    for path <- ["/", "/etc", "/run", root <> "/.ssh", root <> "/missing"],
        do: assert({:error, _} = Folders.browse(path))
  end

  test "creates folders", %{root: root} do
    assert {:ok, path} = Folders.create(root, " Books ")
    assert path == Path.join(root, "Books")
    assert File.dir?(path)

    for name <- ["Books", "", ".hidden", "../out", "a/b"],
        do: assert({:error, _} = Folders.create(root, name))

    assert {:error, _} = Folders.create("/tmp", "out")
  end

  describe "added places" do
    setup do
      other = Path.expand("tmp/test_places")
      for path <- ["Shows", ".ssh"], do: File.mkdir_p!(Path.join(other, path))
      on_exit(fn -> File.rm_rf!(other) end)
      %{other: other}
    end

    test "can be used until they are removed", %{root: root, other: other} do
      assert {:error, _} = Folders.validate(other <> "/Shows")

      assert {:ok, ^other} = Folders.add_place(" #{other}/Shows/.. ")
      assert {:error, _} = Folders.add_place(other)

      assert Folders.places() == [
               %{path: root, added: false, found: true},
               %{path: other, added: true, found: true}
             ]

      assert Folders.validate(other <> "/Shows") == {:ok, other <> "/Shows"}
      assert Folders.validate(other) == {:ok, other}
      assert {:error, _} = Folders.validate(other <> "/.ssh")

      # Such as a disk that isn't connected
      File.rm_rf!(other)
      assert %{path: ^other, found: false} = List.last(Folders.places())
      assert Folders.roots() == [root]

      assert :ok = Folders.remove_place(other)
      assert [%{path: ^root}] = Folders.places()

      # An app that has one of its folders keeps it
      File.mkdir_p!(other <> "/Shows")
      assert {:error, _} = Folders.validate(other <> "/Shows")
      assert Folders.validate_kept(other <> "/Shows") == {:ok, other <> "/Shows"}

      for path <- ["/etc", other <> "/.ssh"],
          do: assert({:error, _} = Folders.validate_kept(path))
    end

    test "can't be those that Homeyard may not open", %{other: other} do
      File.mkdir_p!(other <> "/closed/Films")
      File.chmod!(other <> "/closed", 0o000)
      on_exit(fn -> File.chmod(other <> "/closed", 0o700) end)

      assert {:error, message} = Folders.add_place(other <> "/closed/Films")
      assert message =~ "no access"
    end

    test "can't be those of the system, hidden or missing", %{other: other} do
      File.ln_s!("/etc", Path.join(other, "link"))

      for path <-
            ["/", "/etc", "/usr/share", "/var", other <> "/link", other <> "/.ssh"] ++
              [other <> "/missing", "relative", "", "/mnt\0"] do
        assert {:error, message} = Folders.add_place(path)
        assert is_binary(message)
      end

      assert [%{added: false}] = Folders.places()
    end
  end
end
