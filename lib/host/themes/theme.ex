defmodule Host.Themes.Theme do
  @moduledoc """
  A theme, as described by its `theme.yml`.

  A theme is a folder named after its id, with its wallpapers next to the
  manifest. It only has values and no CSS, so that one made by someone else can't
  hide or change what is on a page.
  """

  @colors ~w(backdrop surface dialog field text text_soft text_label accent accent_light
             on_accent ok warn graph_1 graph_2 terminal terminal_text)

  @corners %{"round" => 1, "soft" => 0.5, "square" => 0}

  @enforce_keys [:id, :name, :tagline, :mode, :corners, :wallpaper, :wallpaper_blur, :colors]
  defstruct @enforce_keys

  @type id :: String.t()
  @type color :: {0..255, 0..255, 0..255}

  @type t :: %__MODULE__{
          id: id(),
          name: String.t(),
          tagline: String.t(),
          mode: :dark | :light,
          corners: number(),
          wallpaper: String.t(),
          wallpaper_blur: String.t(),
          colors: %{String.t() => color()}
        }

  @doc """
  Reads the theme in a folder.
  """
  @spec read(Path.t()) :: {:ok, t()} | {:error, String.t()}
  def read(path) do
    case YamlElixir.read_from_file(Path.join(path, "theme.yml")) do
      {:ok, manifest} when is_map(manifest) -> new(manifest, path)
      {:ok, _other} -> {:error, "is not a map"}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  defp new(manifest, path) do
    with {:ok, id} <- id(manifest["id"], path),
         {:ok, name} <- text(manifest, "name"),
         {:ok, tagline} <- text(manifest, "tagline"),
         {:ok, mode} <- mode(manifest["mode"]),
         {:ok, corners} <- corners(manifest["corners"]),
         {:ok, wallpaper} <- image(manifest["wallpaper"], path),
         {:ok, blur} <- image(manifest["wallpaper_blur"] || wallpaper, path),
         {:ok, colors} <- colors(manifest["colors"]) do
      {:ok,
       %__MODULE__{
         id: id,
         name: name,
         tagline: tagline,
         mode: mode,
         corners: corners,
         wallpaper: wallpaper,
         wallpaper_blur: blur,
         colors: colors
       }}
    end
  end

  # The id and the names of the images are put in CSS, so they can't be any text
  defp id(id, path) do
    if is_binary(id) and id =~ ~r/\A[a-z0-9][a-z0-9-]*\z/ and id == Path.basename(path),
      do: {:ok, id},
      else: {:error, "id must be lowercase letters, digits and dashes, and match the folder"}
  end

  defp image(name, path) do
    cond do
      not is_binary(name) or name not in image_names(path) ->
        {:error, "wallpaper must be a file in its folder"}

      not (name =~ ~r/\A[a-z0-9][a-z0-9_-]*\.(jpg|png|webp)\z/) ->
        {:error, "wallpaper must be a jpg, png or webp with a simple name"}

      true ->
        {:ok, name}
    end
  end

  defp image_names(path) do
    case File.ls(path) do
      {:ok, names} -> names
      {:error, _reason} -> []
    end
  end

  defp text(manifest, key) do
    case manifest[key] do
      text when is_binary(text) and text != "" -> {:ok, text}
      _ -> {:error, "must have text for #{key}"}
    end
  end

  defp mode("dark"), do: {:ok, :dark}
  defp mode("light"), do: {:ok, :light}
  defp mode(_mode), do: {:error, "mode must be dark or light"}

  defp corners(corners) when is_map_key(@corners, corners), do: {:ok, @corners[corners]}
  defp corners(_corners), do: {:error, "corners must be round, soft or square"}

  defp colors(colors) when is_map(colors) do
    parsed = Map.new(@colors, &{&1, color(colors[&1])})

    case for {name, nil} <- parsed, do: name do
      [] -> {:ok, parsed}
      wrong -> {:error, "must have a color such as \"#0a1420\" for #{Enum.join(wrong, ", ")}"}
    end
  end

  defp colors(_colors), do: {:error, "must have colors"}

  defp color("#" <> hex) when byte_size(hex) == 6 do
    case Base.decode16(hex, case: :mixed) do
      {:ok, <<red, green, blue>>} -> {red, green, blue}
      :error -> nil
    end
  end

  defp color(_color), do: nil
end
