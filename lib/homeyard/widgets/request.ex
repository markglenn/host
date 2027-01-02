defmodule Homeyard.Widgets.Request do
  @moduledoc """
  Gets the data of a widget, and takes what is shown out of it.

  Only the address that the user has approved is contacted. Redirects aren't
  followed, as they could lead anywhere.
  """

  alias Homeyard.Widgets.Definition
  alias Homeyard.Widgets.Script

  @timeout :timer.seconds(10)
  @max_bytes 1_000_000
  @max_text 200
  @headers [{"accept", "application/json"}, {"user-agent", "Homeyard"}]

  # More points can't be told apart
  @max_points 200

  @typedoc """
  A number has a `value`, `label` and `detail`. A progress also has the `max` and
  the `percent`, and a graph the numbers in `history`, or `nil` when Homeyard has to
  remember them. A list has `items` with a `value` and `detail`.
  """
  @type shown :: %{required(:type) => atom(), optional(atom()) => any()}

  @doc """
  The server that is contacted with these settings, such as `http://nas:3000`.
  """
  @spec origin(Definition.t(), map()) :: {:ok, String.t()} | :error
  def origin(definition, settings) do
    case definition |> url(settings) |> URI.new() do
      {:ok, %URI{scheme: scheme, host: host} = uri}
      when scheme in ["http", "https"] and host not in [nil, ""] ->
        {:ok, URI.to_string(%URI{scheme: scheme, host: host, port: uri.port})}

      _ ->
        :error
    end
  end

  @spec run(Definition.t(), map(), String.t()) :: {:ok, shown()} | {:error, String.t()}
  def run(definition, settings, approved) do
    if origin(definition, settings) == {:ok, approved} do
      # Also covers looking up the name, connecting, and a server that is slow all along
      task =
        Task.Supervisor.async_nolink(Homeyard.Widgets.TaskSupervisor, fn ->
          # Also ends when nobody waits for it anymore
          {:ok, _timer} = :timer.kill_after(@timeout + 1000)

          with {:ok, data} <- data(definition, settings, approved),
               do: show(definition.show, data)
        end)

      case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
        {:ok, result} -> result
        {:exit, :killed} -> {:error, "This widget uses too much memory"}
        {:exit, _reason} -> {:error, "Something went wrong"}
        nil when definition.script != nil -> {:error, "This widget takes too long"}
        nil -> {:error, "#{approved} takes too long to answer"}
      end
    else
      {:error, "The address has changed, and isn't approved yet"}
    end
  end

  defp data(%{script: nil} = definition, settings, origin) do
    with {:ok, response} <-
           request(:get, url(definition, settings), headers(definition, settings), nil, origin),
         {:ok, body} <- body(response, origin),
         do: decode(body)
  end

  defp data(%{script: script} = definition, settings, origin) do
    Script.limit()
    base = definition |> url(settings) |> String.trim_trailing("/")

    # Every setting is there, also in a widget from before the setting was added
    settings = Map.new(definition.settings, &{&1.id, settings[&1.id] || ""})

    Script.run(script, settings, fn method, path, headers, body ->
      request(method, base <> path, headers, body, origin)
    end)
  end

  defp request(method, url, headers, body, origin) do
    headers = Enum.uniq_by(headers ++ @headers, &elem(&1, 0))
    request = Finch.build(method, url, headers, body)

    collect = fn
      {:status, status}, acc -> {:cont, %{acc | status: status}}
      {:headers, headers}, acc -> {:cont, %{acc | headers: acc.headers ++ headers}}
      {:data, data}, acc -> collect(data, acc)
      _other, acc -> {:cont, acc}
    end

    acc = %{status: nil, headers: [], body: [], size: 0}

    case Finch.stream_while(request, Homeyard.Finch, acc, collect, receive_timeout: @timeout) do
      {:ok, %{size: size}} when size > @max_bytes ->
        {:error, "The answer is too large"}

      {:ok, acc} ->
        headers = Enum.group_by(acc.headers, &elem(&1, 0), &elem(&1, 1))

        {:ok,
         %{
           status: acc.status,
           headers: Map.new(headers, fn {name, values} -> {name, Enum.join(values, ", ")} end),
           body: IO.iodata_to_binary(acc.body)
         }}

      {:error, error, _acc} ->
        {:error, reason(error, origin)}
    end
  end

  defp collect(data, acc) do
    acc = %{acc | body: [acc.body, data], size: acc.size + byte_size(data)}
    if acc.size > @max_bytes, do: {:halt, acc}, else: {:cont, acc}
  end

  defp body(%{status: 200, body: body}, _origin), do: {:ok, body}

  defp body(%{status: status}, origin) when status in [401, 403],
    do: {:error, "#{origin} didn't accept the login"}

  defp body(%{status: status}, origin) when status in 300..399,
    do: {:error, "#{origin} redirects to another address. Fill in that one instead"}

  defp body(%{status: status}, origin),
    do: {:error, "#{origin} answered with error #{status}"}

  defp reason(%{reason: {:tls_alert, _}}, origin),
    do: "The certificate of #{origin} isn't trusted"

  defp reason(%{reason: :nxdomain}, origin), do: "#{origin} doesn't exist"
  defp reason(_error, origin), do: "Can't reach #{origin}"

  defp decode(body) do
    with {:error, _} <- Jason.decode(body),
         do: {:error, "The answer isn't JSON. Is the address right?"}
  end

  defp url(definition, settings) do
    urls = for %{type: :url, id: id} <- definition.settings, do: id

    Definition.fill(definition.url, settings, fn id, value ->
      if id in urls, do: value, else: URI.encode(value, &URI.char_unreserved?/1)
    end)
  end

  defp headers(definition, settings) do
    auth =
      case definition.basic_auth do
        nil ->
          []

        {user, password} ->
          login = Definition.fill(user, settings) <> ":" <> Definition.fill(password, settings)
          [{"authorization", "Basic " <> Base.encode64(login)}]
      end

    [{"accept", "application/json"}, {"user-agent", "Homeyard"}] ++
      auth ++
      for {name, value} <- definition.headers, do: {name, Definition.fill(value, settings)}
  end

  @doc """
  Takes what is shown out of the data.
  """
  @spec show(Definition.show(), any()) :: {:ok, shown()} | {:error, String.t()}
  def show(%{type: :list} = show, data) do
    case at(data, show.items) do
      items when is_list(items) ->
        items =
          items
          |> Stream.map(&%{value: value(show.value, &1), detail: value(show.detail, &1)})
          |> Stream.filter(& &1.value)
          |> Enum.take(show.limit)

        {:ok, %{type: :list, items: items, label: show.label, empty: show.empty}}

      _ ->
        missing(show.items)
    end
  end

  def show(show, data) do
    with value when value != nil <- value(show.value, data),
         shown = %{
           type: show.type,
           value: value,
           label: show.label,
           detail: value(show.detail, data)
         },
         {:ok, more} <- more(show, at(data, show.value.path), data) do
      {:ok, Map.merge(shown, more)}
    else
      nil -> missing(show.value.path)
      {:error, message} -> {:error, message}
    end
  end

  defp more(%{type: :number}, _number, _data), do: {:ok, %{}}

  defp more(%{value: %{path: path}}, number, _data) when not is_number(number),
    do: {:error, "#{Enum.join(path, ".")} isn't a number in the answer"}

  defp more(%{type: :progress, max: max}, number, _data) when is_number(max),
    do: {:ok, %{max: nil, percent: percent(number, max)}}

  defp more(%{type: :progress, max: %{path: path} = spec}, number, data) do
    case at(data, path) do
      max when is_number(max) and max > 0 ->
        {:ok, %{max: value(spec, data), percent: percent(number, max)}}

      _ ->
        {:error, "#{Enum.join(path, ".")} isn't a number above 0 in the answer"}
    end
  end

  defp more(%{type: :graph, history: nil} = show, number, _data),
    do: {:ok, %{history: nil, number: number, from: show.from}}

  defp more(%{type: :graph, history: %{path: path, value: value}} = show, number, data) do
    case at(data, path) do
      points when is_list(points) ->
        history = for point <- points, number = at(point, value), is_number(number), do: number
        {:ok, %{history: thin(history), number: number, from: show.from}}

      _ ->
        missing(path)
    end
  end

  defp percent(number, max), do: (100 * number / max) |> max(0.0) |> min(100.0) |> Float.round(1)

  defp thin(history), do: Enum.take_every(history, ceil(max(length(history), 1) / @max_points))

  defp missing(path), do: {:error, "The answer has no #{Enum.join(path, ".")}"}

  defp value(nil, _data), do: nil

  defp value(spec, data) do
    case at(data, spec.path) do
      raw when is_number(raw) or is_boolean(raw) or (is_binary(raw) and raw != "") ->
        raw = if is_binary(raw), do: String.slice(raw, 0, @max_text), else: raw

        spec
        |> Map.take([:format, :decimals, :before, :after])
        |> Map.put(:raw, spec.names[to_string(raw)] || raw)

      _ ->
        nil
    end
  end

  defp at(data, []), do: data
  defp at(data, ["@item" | path]), do: at(data, path)

  # For objects such as {"example.com": 12}
  defp at(data, [part | path]) when part in ["@key", "@value"] do
    with %{} <- data, [{key, value}] <- Map.to_list(data) do
      at(if(part == "@key", do: key, else: value), path)
    else
      _ -> nil
    end
  end

  defp at(data, [key | path]) when is_map(data), do: at(data[key], path)

  defp at(data, [key | path]) when is_list(data) do
    case Integer.parse(key) do
      {index, ""} when index >= 0 -> data |> Enum.at(index) |> at(path)
      _ -> nil
    end
  end

  defp at(_data, _path), do: nil
end
