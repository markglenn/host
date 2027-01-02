defmodule Homeyard.Widgets.Definition do
  @moduledoc """
  A kind of widget, as described by its `widget.yml`: the settings it needs,
  where it gets its data, and how that is shown.

  It has no HTML, and its only code is a script in a sandbox, see
  `Homeyard.Widgets.Script`. So one made by someone else can only do what is checked here. The address it contacts is either fixed, or a setting that the
  user fills in. Other settings can't change it.
  """

  alias Homeyard.Widgets.Script

  @enforce_keys [:id, :name, :description, :size, :settings, :url, :every, :show]
  defstruct @enforce_keys ++ [apps: [], headers: [], basic_auth: nil, script: nil]

  @type setting :: %{
          id: String.t(),
          label: String.t(),
          type: :text | :number | :url | :secret | :choice,
          help: String.t() | nil,
          options: [String.t()],
          optional: boolean()
        }

  @typedoc "Where a value is in the response, and how to write it"
  @type value :: %{
          path: [String.t()],
          format: :plain | :bytes,
          decimals: 0..6 | nil,
          before: String.t(),
          after: String.t(),
          names: %{String.t() => String.t()}
        }

  @type t :: %__MODULE__{
          id: String.t(),
          name: String.t(),
          description: String.t(),
          size: :small | :wide,
          apps: [String.t()],
          settings: [setting()],
          url: String.t(),
          headers: [{String.t(), String.t()}],
          basic_auth: {String.t(), String.t()} | nil,
          script: String.t() | nil,
          every: pos_integer(),
          show: show()
        }

  @typedoc """
  A `:progress` also has the `max`, a value or a number. A `:graph` has the
  `history`, where the numbers are in the response. Without it, Homeyard remembers the
  values. A `:list` has the `items`, and the paths of its values start at an item.
  """
  @type show :: %{
          required(:type) => :number | :progress | :graph | :list,
          required(:value) => value(),
          required(:label) => String.t() | nil,
          required(:detail) => value() | nil,
          optional(:max) => value() | number(),
          optional(:history) => %{path: [String.t()], value: [String.t()]} | nil,
          optional(:from) => :zero | :lowest,
          optional(:items) => [String.t()],
          optional(:limit) => 1..20,
          optional(:empty) => String.t()
        }

  @types %{
    "text" => :text,
    "number" => :number,
    "url" => :url,
    "secret" => :secret,
    "choice" => :choice
  }
  @shows %{"number" => :number, "progress" => :progress, "graph" => :graph, "list" => :list}
  @show_keys %{
    number: [],
    progress: ["max"],
    graph: ~w(history from),
    list: ~w(items limit empty)
  }
  @formats %{"plain" => :plain, "bytes" => :bytes}
  @units %{"s" => 1, "m" => 60, "h" => 3600}
  @placeholder ~r/\{([^{}]*)\}/

  @doc """
  Reads the definition in a folder.
  """
  @spec read(Path.t()) :: {:ok, t()} | {:error, String.t()}
  def read(path) do
    with {:ok, manifest} <- YamlElixir.read_from_file(Path.join(path, "widget.yml")),
         {:ok, definition} <- parse(manifest, script(path)) do
      if definition.id == Path.basename(path),
        do: {:ok, definition},
        else: {:error, "id must match the folder"}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  defp script(path) do
    case File.read(Path.join(path, "script.lua")) do
      {:ok, script} -> script
      {:error, _reason} -> nil
    end
  end

  @spec parse(any(), String.t() | nil) :: {:ok, t()} | {:error, String.t()}
  def parse(manifest, script \\ nil) do
    {:ok, parse!(manifest, script)}
  catch
    {:invalid, message} -> {:error, message}
  end

  defp parse!(manifest, script) do
    known!(manifest, ~w(id name description size apps settings fetch show), "the widget")
    fetch = manifest["fetch"]
    known!(fetch, ~w(url headers basic_auth script every), "fetch")
    settings = settings!(manifest["settings"] || [])

    %__MODULE__{
      id: id!(manifest["id"], "id"),
      name: text!(manifest["name"], "name"),
      description: text!(manifest["description"], "description"),
      size: one_of!(manifest["size"], %{"small" => :small, "wide" => :wide}, "size"),
      apps: apps!(manifest["apps"] || []),
      settings: settings,
      url: url!(fetch["url"], settings),
      headers: headers!(fetch["headers"] || %{}, settings),
      basic_auth: basic_auth!(fetch["basic_auth"], settings),
      script: script!(fetch, script),
      every: every!(fetch["every"] || "1m"),
      show: show!(manifest["show"])
    }
  end

  defp apps!(apps) when is_list(apps), do: Enum.map(apps, &id!(&1, "an app"))
  defp apps!(_apps), do: invalid("apps must be a list")

  defp settings!(settings) when is_list(settings) do
    settings = Enum.map(settings, &setting!/1)
    ids = Enum.map(settings, & &1.id)
    if ids != Enum.uniq(ids), do: invalid("settings must have different ids")
    settings
  end

  defp settings!(_settings), do: invalid("settings must be a list")

  defp setting!(setting) do
    known!(setting, ~w(id label type help options optional), "a setting")
    id = id!(setting["id"], "the id of a setting")
    type = one_of!(setting["type"] || "text", @types, "the type of #{id}")
    options = setting["options"] || []

    if type == :choice and
         not (is_list(options) and options != [] and Enum.all?(options, &is_binary/1)),
       do: invalid("#{id} must have a list of options")

    %{
      id: id,
      label: text!(setting["label"], "the label of #{id}"),
      type: type,
      help: optional_text!(setting["help"], "the help of #{id}"),
      options: options,
      optional: setting["optional"] == true
    }
  end

  # The part that says which server is contacted can't have other placeholders
  defp url!(url, settings) do
    url = text!(url, "the url")
    used!(url, settings, "the url")
    urls = for %{type: :url, id: id} <- settings, do: "{#{id}}"

    rest =
      case Regex.run(~r/\A(\{[^{}]*\}|https?:\/\/[A-Za-z0-9.:\-]+)(?=[\/?]|\z)/, url) do
        ["{" <> _ = placeholder, _] ->
          if placeholder not in urls, do: invalid_url()
          binary_part(url, byte_size(placeholder), byte_size(url) - byte_size(placeholder))

        [origin, _] ->
          if match?({:ok, %URI{host: host}} when host not in [nil, ""], URI.new(origin)),
            do: binary_part(url, byte_size(origin), byte_size(url) - byte_size(origin)),
            else: invalid_url()

        nil ->
          invalid_url()
      end

    if Enum.any?(urls, &String.contains?(rest, &1)), do: invalid_url()
    if rest =~ ~r/[\s#[:cntrl:]]/, do: invalid("the url can't have spaces or #")
    url
  end

  defp invalid_url,
    do: invalid("the url must start with http(s):// and a server, or with a setting of type url")

  defp headers!(headers, settings) when is_map(headers) do
    for {name, value} <- headers do
      if not (is_binary(name) and name =~ ~r/\A[A-Za-z0-9-]+\z/) or
           String.downcase(name) in ~w(host content-length transfer-encoding connection),
         do: invalid("a header can't be named #{inspect(name)}")

      value = text!(value, "the header #{name}")
      if value =~ ~r/[[:cntrl:]]/, do: invalid("the header #{name} must be a single line")
      used!(value, settings, "the header #{name}")
      {String.downcase(name), value}
    end
  end

  defp headers!(_headers, _settings), do: invalid("headers must be a map")

  defp basic_auth!(nil, _settings), do: nil

  defp basic_auth!([user, password], settings) when is_binary(user) and is_binary(password) do
    used!(user <> password, settings, "basic_auth")
    {user, password}
  end

  defp basic_auth!(_other, _settings), do: invalid("basic_auth must be a user and a password")

  defp script!(%{"script" => name} = fetch, script) do
    if name != "script.lua" or script == nil,
      do: invalid("script must be script.lua, a file next to widget.yml")

    if fetch["headers"] || fetch["basic_auth"],
      do: invalid("a script sets the headers and the login by itself")

    if String.contains?(fetch["url"], "?"),
      do: invalid("the url for a script can't have a ?, as the script adds the path")

    with {:error, message} <- Script.validate(script), do: invalid(message)
    script
  end

  defp script!(_fetch, _script), do: nil

  defp used!(text, settings, what) do
    ids = Enum.map(settings, & &1.id)

    for [_, id] <- Regex.scan(@placeholder, text), id not in ids do
      invalid("#{what} uses {#{id}}, which isn't a setting")
    end
  end

  defp every!(every) do
    with true <- is_binary(every),
         [_, number, unit] <- Regex.run(~r/\A(\d{1,5})([smh])\z/, every),
         seconds when seconds in 10..86_400 <- String.to_integer(number) * @units[unit] do
      seconds
    else
      _ -> invalid("every must be between 10s and 24h, such as 5m")
    end
  end

  defp show!(show) do
    if not is_map(show), do: invalid("show must have a type and a value")
    type = one_of!(show["type"], @shows, "the type of show")
    known!(show, ~w(type value label detail) ++ @show_keys[type], "a #{type}")

    Map.merge(show!(type, show), %{
      type: type,
      value: value!(show["value"], "value"),
      label: optional_text!(show["label"], "the label"),
      detail: show["detail"] && value!(show["detail"], "detail")
    })
  end

  defp show!(:number, _show), do: %{}

  defp show!(:progress, %{"max" => max}) when is_number(max) do
    if max <= 0, do: invalid("max must be more than 0")
    %{max: max}
  end

  defp show!(:progress, show), do: %{max: value!(show["max"], "max")}

  defp show!(:graph, show) do
    %{
      history: show["history"] && history!(show["history"]),
      from: one_of!(show["from"] || "zero", %{"zero" => :zero, "lowest" => :lowest}, "from")
    }
  end

  defp show!(:list, show) do
    limit = Map.get(show, "limit", 5)
    if limit not in 1..20, do: invalid("limit must be 1 to 20")

    %{
      items: path!(show["items"], "items"),
      limit: limit,
      empty: optional_text!(show["empty"], "empty") || "Nothing here"
    }
  end

  defp history!(path) when is_binary(path), do: history!(%{"path" => path})

  defp history!(history) do
    known!(history, ~w(path value), "history")

    %{
      path: path!(history["path"], "the path of history"),
      value: path!(history["value"] || "@item", "the value of history")
    }
  end

  defp path!(path, what), do: path |> text!(what) |> String.split(".")

  defp value!(path, what) when is_binary(path), do: value!(%{"path" => path}, what)

  defp value!(value, what) do
    known!(value, ~w(path format decimals before after names), what)
    decimals = value["decimals"]
    names = value["names"] || %{}

    if decimals != nil and decimals not in 0..6,
      do: invalid("the decimals of #{what} must be 0 to 6")

    if not (is_map(names) and Enum.all?(names, fn {_, name} -> is_binary(name) end)),
      do: invalid("the names of #{what} must be a map with texts")

    %{
      path: path!(value["path"], "the path of #{what}"),
      format: one_of!(value["format"] || "plain", @formats, "the format of #{what}"),
      decimals: decimals,
      before: optional_text!(value["before"], "before") || "",
      after: optional_text!(value["after"], "after") || "",
      names: Map.new(names, fn {key, name} -> {to_string(key), name} end)
    }
  end

  # A mistake in a name would otherwise go unnoticed
  defp known!(map, keys, what) when is_map(map) do
    case Map.keys(map) -- keys do
      [] -> :ok
      [key | _] -> invalid("#{what} can't have #{inspect(key)}")
    end
  end

  defp known!(_other, keys, what), do: invalid("#{what} must have #{Enum.join(keys, ", ")}")

  defp id!(id, what) do
    if is_binary(id) and id =~ ~r/\A[a-z0-9][a-z0-9-]*\z/,
      do: id,
      else: invalid("#{what} must be lowercase letters, digits and dashes")
  end

  defp text!(text, _what) when is_binary(text) and text != "", do: text
  defp text!(_text, what), do: invalid("#{what} must be a text")

  defp optional_text!(nil, _what), do: nil
  defp optional_text!(text, what), do: text!(text, what)

  defp one_of!(value, options, _what) when is_map_key(options, value), do: options[value]

  defp one_of!(_value, options, what),
    do: invalid("#{what} must be #{options |> Map.keys() |> Enum.join(" or ")}")

  @spec invalid(String.t()) :: no_return()
  defp invalid(message), do: throw({:invalid, message})

  @doc """
  Puts the settings in a text that was checked by `parse/1`.
  """
  @spec fill(String.t(), %{String.t() => String.t()}, (String.t(), String.t() -> String.t())) ::
          String.t()
  def fill(text, settings, encode \\ fn _id, value -> value end),
    do: Regex.replace(@placeholder, text, fn _, id -> encode.(id, settings[id] || "") end)
end
