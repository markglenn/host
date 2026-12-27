defmodule Host.Widgets.Request do
  @moduledoc """
  Gets the data of a widget, and takes what is shown out of it.

  Only the address that the user has approved is contacted. Redirects aren't
  followed, as they could lead anywhere.
  """

  alias Host.Widgets.Definition

  @timeout :timer.seconds(10)
  @max_bytes 1_000_000
  @max_text 200

  @type shown :: %{
          value: map(),
          label: String.t() | nil,
          detail: map() | nil
        }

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
      # Also covers looking up the name, connecting, and a server that is slow all
      # along. The task is linked, so it ends when nobody waits for it anymore
      task =
        Task.Supervisor.async(Host.Widgets.TaskSupervisor, fn ->
          with {:ok, body} <- get(definition, settings, approved),
               {:ok, data} <- decode(body),
               do: show(definition.show, data)
        end)

      case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
        {:ok, result} -> result
        nil -> {:error, "#{approved} takes too long to answer"}
      end
    else
      {:error, "The address has changed, and isn't approved yet"}
    end
  end

  defp get(definition, settings, origin) do
    request = Finch.build(:get, url(definition, settings), headers(definition, settings))

    collect = fn
      {:status, status}, acc -> {:cont, %{acc | status: status}}
      {:data, _data}, %{status: status} = acc when status != 200 -> {:halt, acc}
      {:data, data}, acc -> collect(data, acc)
      _other, acc -> {:cont, acc}
    end

    acc = %{status: nil, body: [], size: 0}

    case Finch.stream_while(request, Host.Finch, acc, collect, receive_timeout: @timeout) do
      {:ok, acc} -> response(acc, origin)
      {:error, error, _acc} -> {:error, reason(error, origin)}
    end
  end

  defp collect(data, acc) do
    acc = %{acc | body: [acc.body, data], size: acc.size + byte_size(data)}
    if acc.size > @max_bytes, do: {:halt, acc}, else: {:cont, acc}
  end

  defp response(%{size: size}, _origin) when size > @max_bytes,
    do: {:error, "The answer is too large"}

  defp response(%{status: 200, body: body}, _origin), do: {:ok, IO.iodata_to_binary(body)}

  defp response(%{status: status}, origin) when status in [401, 403],
    do: {:error, "#{origin} didn't accept the login"}

  defp response(%{status: status}, origin) when status in 300..399,
    do: {:error, "#{origin} redirects to another address. Fill in that one instead"}

  defp response(%{status: status}, origin),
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

    [{"accept", "application/json"}, {"user-agent", "Host"}] ++
      auth ++
      for {name, value} <- definition.headers, do: {name, Definition.fill(value, settings)}
  end

  @doc """
  Takes what is shown out of the data.
  """
  @spec show(map(), any()) :: {:ok, shown()} | {:error, String.t()}
  def show(show, data) do
    case value(show.value, data) do
      nil ->
        {:error, "The answer has no #{Enum.join(show.value.path, ".")}"}

      value ->
        {:ok, %{value: value, label: show.label, detail: show.detail && value(show.detail, data)}}
    end
  end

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
  defp at(data, [key | path]) when is_map(data), do: at(data[key], path)

  defp at(data, [key | path]) when is_list(data) do
    case Integer.parse(key) do
      {index, ""} when index >= 0 -> data |> Enum.at(index) |> at(path)
      _ -> nil
    end
  end

  defp at(_data, _path), do: nil
end
