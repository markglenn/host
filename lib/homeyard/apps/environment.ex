defmodule Homeyard.Apps.Environment do
  @moduledoc """
  The environment variables of an app of the store, of which the values can be
  chosen when it is installed.

  They come from the app's Compose file, and from the `environment` in its
  manifest, which describes them and can have others that aren't set. For the
  images of LinuxServer.io that is made from their data.

  What is chosen is kept in the app's `.env`, so it stays when the app is updated.
  Some already use a variable of Homeyard there, such as `APP_PASSWORD`. For others the
  value in the Compose file is replaced by a variable. What it was is kept in that
  file under `x-homeyard-environment`, which Compose ignores, to go back to it.
  """

  alias Homeyard.Apps.App

  @prefix "APP_ENV_"
  @username "APP_USERNAME"
  @original "x-homeyard-environment"

  # The values that can be replaced, although they are from Homeyard
  @own %{
    "${APP_PASSWORD}" => "APP_PASSWORD",
    "${APP_UID}" => "APP_UID",
    "${APP_GID}" => "APP_GID",
    "${APP_TIMEZONE}" => "APP_TIMEZONE"
  }

  @typedoc """
  A variable. One with `managed` can't be chosen, and that is the reason why.

  The `default` is `nil` when Homeyard has one, or when it isn't set. The groups are
  `:main` for what the app is started with, `:optional` for what isn't set, and
  `:common` for what nearly every app has.
  """
  @type entry :: %{
          name: String.t(),
          default: String.t() | nil,
          variable: String.t() | nil,
          group: :main | :optional | :common,
          secret?: boolean(),
          description: String.t() | nil,
          example: String.t() | nil,
          managed: String.t() | nil
        }

  @doc """
  The variables of an app, sorted by name.
  """
  @spec list(App.t()) :: [entry()]
  def list(%App{source: source}) when source in [:compose, :adopted], do: []

  def list(app) do
    # The file can be gone, for a page that still shows an app being uninstalled
    with {:ok, text} <- App.fetch_compose(app),
         {:ok, compose} <- YamlElixir.read_from_string(text) do
      compose |> reset() |> entries(app)
    else
      {:error, _error} -> []
    end
  end

  defp entries(compose, app) do
    {helpers, services} = Enum.split_with(compose["services"] || %{}, &helper?/1)

    set =
      for {_service, service} <- services, {name, value} <- environment(service) do
        entry(name, to_string(value), app.environment[name] || %{})
      end

    names = Enum.map(set, & &1.name)
    unset = for {name, about} <- app.environment, name not in names, do: entry(name, nil, about)

    # A database and such are only used by the app itself
    internal =
      for {service, content} <- helpers, {name, _value} <- environment(content) do
        %{entry(name, nil, %{}) | managed: "Belongs to the #{service} that comes with the app"}
      end

    Enum.sort_by(Enum.uniq_by(set ++ unset, & &1.name) ++ internal, & &1.name)
  end

  defp helper?({_name, %{"labels" => %{"homeyard.helper" => helper}}}),
    do: to_string(helper) == "true"

  defp helper?(_service), do: false

  defp environment(%{"environment" => %{} = environment}), do: environment
  defp environment(_service), do: %{}

  defp entry(name, value, about) do
    managed = about["managed"] || managed(value)

    variable =
      cond do
        managed -> nil
        variable = @own[value] -> variable
        # Homeyard shows it with the password
        about["username"] == true -> @username
        true -> @prefix <> name
      end

    %{
      name: name,
      default: if(not is_map_key(@own, value), do: value),
      variable: variable,
      group: group(value, variable),
      secret?: variable == "APP_PASSWORD" or about["secret"] == true,
      description: about["description"],
      example: about["example"],
      managed: managed
    }
  end

  defp group(nil, _variable), do: :optional

  defp group(_value, variable) when variable in ["APP_UID", "APP_GID", "APP_TIMEZONE"],
    do: :common

  defp group(_value, _variable), do: :main

  # Changing these would break what they belong together with
  defp managed(nil), do: nil
  defp managed(value) when is_map_key(@own, value), do: nil

  defp managed(value) do
    cond do
      value =~ "${APP_PORT}" or value =~ "${APP_BIND}" -> "Follows the port above"
      value =~ "${APP_SECRET}" -> "Has a key that Homeyard makes"
      value =~ "$" -> "Filled in by Homeyard"
      true -> nil
    end
  end

  @doc """
  Turns values by the name in the app into variables for its `.env`. Those that
  are empty are left out, as they keep their default.
  """
  @spec variables(App.t(), map()) :: {:ok, map()} | {:error, String.t()}
  def variables(app, values) do
    entries = for entry <- list(app), entry.managed == nil, into: %{}, do: {entry.name, entry}

    values
    |> Enum.reject(fn {_name, value} -> String.trim(value) == "" end)
    |> Enum.reduce_while({:ok, %{}}, fn {name, value}, {:ok, variables} ->
      with %{variable: variable} <-
             entries[name] || {:error, "#{name} can't be chosen for #{app.name}"},
           :ok <- validate(name, variable, value) do
        {:cont, {:ok, Map.put(variables, variable, value)}}
      else
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  defp validate(name, variable, value) do
    cond do
      not String.valid?(value) or value =~ ~r/[\r\n\0]/ ->
        {:error, "#{name} can only have one line"}

      String.length(value) > 1000 ->
        {:error, "#{name} is too long"}

      # Compose can't read an .env file with one that isn't closed
      value =~ ~r/\A\s*["'`]/ ->
        {:error, "#{name} can't start with a quote"}

      # Images aren't made for root
      variable in ["APP_UID", "APP_GID"] and not (value =~ ~r/\A[1-9]\d{0,9}\z/) ->
        {:error, "#{name} must be a number above 0"}

      variable == "APP_TIMEZONE" and not (value =~ ~r{\A[\w+/-]+\z}) ->
        {:error, "#{name} must be a timezone, such as Europe/Amsterdam"}

      true ->
        :ok
    end
  end

  @doc """
  The values that were chosen for an installed app, by the name in the app. Those
  that are the same as in `defaults` aren't seen as chosen.
  """
  @spec chosen(App.t(), map(), map()) :: map()
  def chosen(app, variables, defaults) do
    for %{managed: nil, name: name, variable: variable} <- list(app),
        value = variables[variable],
        value != defaults[variable],
        into: %{},
        do: {name, value}
  end

  @doc """
  Has the Compose file use the variables that were chosen, and the defaults for
  the others.
  """
  @spec put(String.t(), App.t(), map()) :: String.t()
  def put(compose, app, variables) do
    current = YamlElixir.read_from_string!(compose)
    original = reset(current)

    # Those with a variable of Homeyard already use it
    chosen =
      for %{variable: variable} = entry <- entries(original, app),
          entry.default != nil or entry.group == :optional,
          is_map_key(variables, variable),
          do: {entry.name, entry.group, "${#{variable}}"}

    replaced =
      for {name, service} = pair <- original["services"] || %{},
          not helper?(pair),
          new = replacements(name, service, chosen),
          new != %{},
          into: %{},
          do: {name, new}

    cond do
      replaced != %{} -> original |> replace(replaced) |> Jason.encode!(pretty: true)
      original != current -> Jason.encode!(original, pretty: true)
      true -> compose
    end
  end

  # One that isn't set yet is for the app itself
  defp replacements(service_name, service, chosen) do
    for {name, group, value} <- chosen,
        is_map_key(environment(service), name) or
          (group == :optional and service_name == "server"),
        into: %{},
        do: {name, value}
  end

  defp replace(compose, replaced) do
    originals =
      Map.new(replaced, fn {name, new} ->
        environment = environment(compose["services"][name])
        # Without a value for those that weren't set
        {name, Map.new(new, fn {key, _value} -> {key, environment[key]} end)}
      end)

    replaced
    |> Enum.reduce(compose, fn {name, new}, compose ->
      update_in(
        compose,
        ["services", name],
        &Map.put(&1, "environment", Map.merge(environment(&1), new))
      )
    end)
    |> Map.put(@original, originals)
  end

  # The Compose file as it was before anything was chosen
  defp reset(compose) do
    {originals, compose} = Map.pop(compose, @original, %{})

    Enum.reduce(originals, compose, fn {name, values}, compose ->
      {unset, set} = Enum.split_with(values, fn {_key, value} -> value == nil end)

      update_in(compose, ["services", name], fn service ->
        environment =
          service
          |> environment()
          |> Map.drop(Enum.map(unset, &elem(&1, 0)))
          |> Map.merge(Map.new(set))

        if environment == %{},
          do: Map.delete(service, "environment"),
          else: Map.put(service, "environment", environment)
      end)
    end)
  end

  @doc """
  The variables that the data of an app may depend on, such as a password that is
  only used the first time it starts. Without those that are the same as in
  `defaults`, as they will be the same again.
  """
  @spec kept(map(), map()) :: map()
  def kept(variables, defaults) do
    Map.filter(variables, fn {name, value} ->
      (name in ["APP_PASSWORD", @username, "APP_UID", "APP_GID"] or
         String.starts_with?(name, @prefix)) and defaults[name] != value
    end)
  end

  @doc """
  The username that was chosen, if it was.
  """
  @spec username(map()) :: String.t() | nil
  def username(variables), do: variables[@username]
end
