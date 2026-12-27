defmodule Host.ThemesTest do
  use Host.DataCase

  alias Host.Themes
  alias Host.Themes.Theme

  @tag :tmp_dir
  test "explains what is wrong with a theme", %{tmp_dir: dir} do
    dusk = Application.app_dir(:host, "priv/themes/dusk")
    path = Path.join(dir, "mine")
    File.mkdir_p!(path)
    File.write!(Path.join(path, "wallpaper.jpg"), "")

    valid =
      dusk |> Path.join("theme.yml") |> File.read!() |> String.replace("id: dusk", "id: mine")

    read = fn from, to ->
      assert from == "" or valid =~ from
      File.write!(Path.join(path, "theme.yml"), String.replace(valid, from, to))
      Theme.read(path)
    end

    assert {:error, "wallpaper must be a file" <> _} = read.("", "")

    # The other pages then have the same wallpaper as the home screen
    assert {:ok, %{wallpaper_blur: "wallpaper.jpg"}} =
             read.("wallpaper_blur: wallpaper-blur.jpg\n", "")

    File.write!(Path.join(path, "wallpaper-blur.jpg"), "")
    assert {:ok, %{id: "mine", mode: :dark, corners: 1} = theme} = read.("", "")
    assert theme.colors["backdrop"] == {10, 20, 32}

    assert {:error, "id" <> _} = read.("id: mine", "id: other")
    assert {:error, "mode" <> _} = read.("mode: dark", "mode: red")
    assert {:error, "corners" <> _} = read.("corners: round", "corners: 3px")
    assert {:error, "must have text for name"} = read.("name: Dusk\n", "")
    assert {:error, "wallpaper" <> _} = read.("wallpaper: wall", "wallpaper: ../mine/wall")

    # Only colors, as anything else would end up in the CSS of the page
    for wrong <- ["", "red", "\"#fff\"", "\"#0a1420;}\"", "\"url(//x)\"", "#0a1420"] do
      assert {:error, "must have a color" <> message} =
               read.(~s(backdrop: "#0a1420"), "backdrop: #{wrong}")

      assert message =~ "for backdrop"
    end

    File.write!(Path.join(path, "bad)name.jpg"), "")

    assert {:error, "wallpaper" <> _} =
             read.("wallpaper: wallpaper.jpg", "wallpaper: bad)name.jpg")
  end

  test "has valid themes, with the default one first" do
    ids = Enum.map(Themes.list(), & &1.id)
    assert hd(ids) == "dusk"
    assert Enum.sort(ids) == Enum.sort(File.ls!(Application.app_dir(:host, "priv/themes")))
  end

  test "has themes with readable text" do
    pairs =
      for(text <- ~w(text text_soft text_label ok warn), do: {text, "surface"}) ++
        for(on <- ~w(dialog field), text <- ~w(text text_soft), do: {text, on}) ++
        [{"text", "backdrop"}, {"on_accent", "accent"}, {"terminal_text", "terminal"}]

    for theme <- Themes.list(), {text, background} <- pairs do
      contrast = contrast(theme.colors[text], theme.colors[background])
      assert contrast >= 4.5, "#{theme.id}: #{text} on #{background} is only #{contrast}"
    end
  end

  test "remembers the chosen theme" do
    assert Themes.current().id == "dusk"

    Themes.subscribe()
    assert :ok = Themes.choose("ember")
    assert_receive {:theme_changed, %Theme{id: "ember"}}
    assert Themes.current().id == "ember"

    assert :ok = Themes.choose("aurora")
    assert Themes.current().id == "aurora"

    assert {:error, :not_found} = Themes.choose("../themes/dusk")
    assert Themes.current().id == "aurora"
  end

  test "falls back when the chosen theme is gone" do
    Host.Settings.put("theme", "removed")
    assert Themes.current().id == "dusk"
  end

  # The contrast ratio of WCAG 2
  defp contrast(one, other) do
    [dark, light] = Enum.sort([luminance(one), luminance(other)])
    Float.round((light + 0.05) / (dark + 0.05), 2)
  end

  defp luminance({red, green, blue}),
    do: 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)

  defp linear(value) when value / 255 <= 0.04045, do: value / 255 / 12.92
  defp linear(value), do: :math.pow((value / 255 + 0.055) / 1.055, 2.4)
end
