defmodule Homeyard.Widgets do
  @moduledoc """
  The widgets that get their data from somewhere else, such as an app.

  The kinds are described in `priv/widgets`. `Homeyard.Widgets.Poller` keeps the data
  of those that the user has set up, and `Homeyard.Home` has their place.
  """

  require Logger

  alias Homeyard.Settings
  alias Homeyard.Widgets.Definition
  alias Homeyard.Widgets.Instance
  alias Homeyard.Widgets.Poller
  alias Homeyard.Widgets.Request

  @setting "widgets"
  @max_length 500

  @doc """
  Lists the kinds of widgets. Invalid ones are logged and left out.
  """
  @spec definitions() :: [Definition.t()]
  def definitions do
    for path <- Path.wildcard(Path.join(dir(), "*/")), definition = read(path) do
      definition
    end
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  @doc """
  The kinds of widgets for an app that the user hasn't set up yet.
  """
  @spec for_app(String.t()) :: [Definition.t()]
  def for_app(app_id) do
    used = Enum.map(list(), & &1.kind)
    Enum.filter(definitions(), &(app_id in &1.apps and &1.id not in used))
  end

  # The id can come from the browser, so it isn't used as a path until it is known
  @spec definition(String.t()) :: Definition.t() | nil
  def definition(id) do
    case File.ls(dir()) do
      {:ok, ids} -> if id in ids, do: read(Path.join(dir(), id))
      {:error, _reason} -> nil
    end
  end

  defp read(path) do
    case Definition.read(path) do
      {:ok, definition} ->
        definition

      {:error, reason} ->
        Logger.error("Invalid widget in #{path}: #{reason}")
        nil
    end
  end

  # Tests can have their own
  defp dir,
    do:
      Application.get_env(:homeyard, :widgets_dir) ||
        Application.app_dir(:homeyard, "priv/widgets")

  @spec list() :: [Instance.t()]
  def list do
    with json when json != nil <- Settings.get(@setting),
         {:ok, widgets} when is_list(widgets) <- Jason.decode(json) do
      for %{
            "id" => id,
            "kind" => kind,
            "title" => title,
            "settings" => settings,
            "origin" => origin
          } <-
            widgets do
        %Instance{id: id, kind: kind, title: title, settings: settings, origin: origin}
      end
    else
      _ -> []
    end
  end

  @spec get(String.t()) :: Instance.t() | nil
  def get(id), do: Enum.find(list(), &(&1.id == id))

  @doc """
  Checks what the user filled in.

  An empty secret keeps the one of the widget that is changed, but not when it
  would be sent to another address.
  """
  @spec validate(Definition.t(), map(), Instance.t() | nil) ::
          {:ok, map(), String.t()} | {:error, String.t()}
  def validate(definition, input, instance \\ nil) do
    result =
      Enum.reduce_while(definition.settings, {:ok, %{}}, fn setting, {:ok, settings} ->
        value = input[setting.id]
        value = if is_binary(value), do: String.trim(value), else: ""

        case clean(setting, value) do
          {:ok, value} -> {:cont, {:ok, Map.put(settings, setting.id, value)}}
          {:error, message} -> {:halt, {:error, message}}
        end
      end)

    with {:ok, settings} <- result,
         {:ok, origin} <- origin(definition, settings),
         {:ok, settings} <- secrets(definition, settings, origin, instance),
         do: {:ok, settings, origin}
  end

  @doc """
  The server that a widget contacts with these settings.
  """
  @spec origin(Definition.t(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def origin(definition, settings) do
    settings =
      for %{type: :url, id: id} <- definition.settings, reduce: settings do
        settings -> Map.update(settings, id, "", &with_scheme(String.trim(&1)))
      end

    with :error <- Request.origin(definition, settings),
         do: {:error, "The address must be one such as http://192.168.1.10:3000"}
  end

  defp clean(%{type: :secret}, ""), do: {:ok, ""}
  defp clean(%{optional: true}, ""), do: {:ok, ""}
  defp clean(%{label: label}, ""), do: {:error, "Fill in #{label}"}

  defp clean(%{label: label} = setting, value) do
    cond do
      String.length(value) > @max_length -> {:error, "#{label} is too long"}
      not String.valid?(value) or value =~ ~r/[[:cntrl:]]/ -> {:error, "#{label} isn't valid"}
      true -> clean_type(setting, value)
    end
  end

  defp clean_type(%{type: :number, label: label}, value) do
    value = String.replace(value, ",", ".")

    if value =~ ~r/\A-?\d+(\.\d+)?\z/,
      do: {:ok, value},
      else: {:error, "#{label} must be a number"}
  end

  defp clean_type(%{type: :choice, options: options, label: label}, value),
    do: if(value in options, do: {:ok, value}, else: {:error, "Choose #{label}"})

  defp clean_type(%{type: :url, label: label}, value) do
    case value |> with_scheme() |> URI.new() do
      {:ok, %URI{scheme: scheme, host: host, userinfo: nil, query: nil, fragment: nil} = uri}
      when scheme in ["http", "https"] and host not in [nil, ""] ->
        {:ok, uri |> URI.to_string() |> String.trim_trailing("/")}

      _ ->
        {:error, "#{label} must be one such as http://192.168.1.10:3000"}
    end
  end

  defp clean_type(_setting, value), do: {:ok, value}

  defp with_scheme(""), do: ""
  defp with_scheme(url), do: if(url =~ ~r/\A[a-z]+:\/\//i, do: url, else: "http://" <> url)

  defp secrets(definition, settings, origin, instance) do
    missing =
      for %{type: :secret} = setting <- definition.settings,
          settings[setting.id] == "",
          do: setting

    # An optional one can only be left out when there was none before
    needed =
      Enum.reject(missing, &(&1.optional and (instance == nil or instance.settings[&1.id] == "")))

    cond do
      needed == [] ->
        {:ok, settings}

      instance == nil ->
        {:error, "Fill in #{hd(needed).label}"}

      instance.origin != origin ->
        {:error, "Fill in #{hd(needed).label} again, as the address is another one"}

      true ->
        {:ok, Map.merge(settings, Map.take(instance.settings, Enum.map(needed, & &1.id)))}
    end
  end

  @doc """
  Gets the data once, to see whether the settings work.
  """
  @spec check(Definition.t(), map(), String.t()) ::
          {:ok, Request.shown()} | {:error, String.t()}
  defdelegate check(definition, settings, origin), to: Request, as: :run

  @doc """
  Saves a new widget, or changes one that has an id.

  What `check/3` returned is shown until the data is fetched again.
  """
  @spec save(map(), {:ok, Request.shown()} | {:error, String.t()}) :: Instance.t()
  def save(attrs, checked) do
    instance = struct!(Instance, Map.put_new_lazy(attrs, :id, &new_id/0))
    widgets = list()

    if Enum.any?(widgets, &(&1.id == instance.id)),
      do: put(Enum.map(widgets, &if(&1.id == instance.id, do: instance, else: &1))),
      else: put(widgets ++ [instance])

    Poller.reload(%{instance.id => checked})
    instance
  end

  @doc """
  Deletes a widget with its settings.
  """
  @spec delete(String.t()) :: :ok
  def delete(id) do
    list() |> Enum.reject(&(&1.id == id)) |> put()
    Poller.reload()
    :ok
  end

  defp new_id, do: "w-" <> Base.encode16(:crypto.strong_rand_bytes(5), case: :lower)

  defp put(widgets),
    do: Settings.put(@setting, Jason.encode!(Enum.map(widgets, &Map.from_struct/1)), log: false)
end
