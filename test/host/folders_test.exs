defmodule Host.FoldersTest do
  use ExUnit.Case, async: false

  alias Host.Folders

  setup do
    [root] = Application.fetch_env!(:host, Folders)[:roots]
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
    apps = Application.fetch_env!(:host, Host.Apps)
    Application.put_env(:host, Host.Apps, Keyword.put(apps, :data_dir, Path.join(root, "Media")))
    on_exit(fn -> Application.put_env(:host, Host.Apps, apps) end)

    assert {:error, _} = Folders.validate(Path.join(root, "Media/Movies"))

    # Neither when it is somewhere inside
    Application.put_env(:host, Host.Apps, Keyword.put(apps, :data_dir, root <> "/Media/Movies"))
    assert {:error, _} = Folders.validate(Path.join(root, "Media"))
  end

  test "creates folders", %{root: root} do
    assert {:ok, path} = Folders.create(root, " Books ")
    assert path == Path.join(root, "Books")
    assert File.dir?(path)

    for name <- ["Books", "", ".hidden", "../out", "a/b"],
        do: assert({:error, _} = Folders.create(root, name))

    assert {:error, _} = Folders.create("/tmp", "out")
  end
end
