defmodule Homeyard.Alerts.Channel do
  @moduledoc """
  Where messages are sent to: a topic of ntfy, or a webhook.
  """

  defstruct [:kind, :url, token: "", page: nil]

  @type t :: %__MODULE__{
          kind: :ntfy | :webhook,
          url: String.t(),
          token: String.t(),
          # The address that Homeyard was opened on, to link to it
          page: String.t() | nil
        }

  @type message :: %{
          event: :problem | :works | :test,
          title: String.t(),
          text: String.t(),
          app: String.t() | nil,
          problem: atom() | nil,
          path: String.t(),
          time: DateTime.t()
        }

  @doc """
  Checks the address. The error is a text for the user.
  """
  @spec check(t()) :: {:ok, t()} | {:error, String.t()}
  def check(%__MODULE__{} = channel) do
    url = String.trim(channel.url)
    token = String.trim(channel.token)

    with {:ok, %URI{scheme: scheme, host: host} = uri}
         when scheme in ["http", "https"] and host not in [nil, ""] <- URI.new(url),
         true <- byte_size(url) <= 2000 do
      cond do
        channel.kind == :ntfy and not topic?(uri) ->
          {:error, "Add a topic to the address, such as https://ntfy.sh/my-topic"}

        # It would end up in a header
        token =~ ~r/[^\x21-\x7e]/ or byte_size(token) > 1000 ->
          {:error, "That isn't an access token"}

        true ->
          {:ok, %{channel | url: url, token: token}}
      end
    else
      _ -> {:error, "Fill in a whole address, which starts with https://"}
    end
  end

  defp topic?(uri) do
    {_server, topic} = split_topic(uri)
    topic =~ ~r/\A[-_A-Za-z0-9]{1,64}\z/ and uri.query == nil and uri.fragment == nil
  end

  # A server can be in a folder of a domain
  defp split_topic(uri) do
    parts = String.split(uri.path || "", "/", trim: true)
    {server, topic} = Enum.split(parts, -1)
    {%{uri | path: "/" <> Enum.join(server, "/")}, List.first(topic) || ""}
  end

  @spec send(t(), message()) :: :ok | {:error, String.t()}
  def send(channel, message) do
    {url, body} = request(channel, message)

    headers =
      [
        {"content-type", "application/json"},
        {"user-agent", "Homeyard"},
        # One that was kept can be dead by the time of the next message
        {"connection", "close"}
      ] ++ if(channel.token != "", do: [{"authorization", "Bearer #{channel.token}"}], else: [])

    :post
    |> Finch.build(url, headers, Jason.encode!(body))
    |> Finch.request(Homeyard.Finch, receive_timeout: 15_000)
    |> case do
      {:ok, %{status: status}} when status in 200..299 -> :ok
      {:ok, %{status: status}} when status in [401, 403] -> {:error, refused(channel, status)}
      {:ok, %{status: status}} -> {:error, "#{host(url)} answered with error #{status}"}
      {:error, _reason} -> {:error, "Homeyard can't reach #{host(url)}"}
    end
  end

  defp refused(%{url: url, token: ""}, status),
    do: "#{host(url)} refused it (#{status}). It may need an access token"

  defp refused(%{url: url}, status), do: "#{host(url)} refused it (#{status})"

  defp host(url), do: URI.parse(url).host

  defp request(%{kind: :ntfy} = channel, message) do
    {server, topic} = channel.url |> URI.parse() |> split_topic()

    body = %{
      topic: topic,
      title: message.title,
      message: message.text,
      priority: if(message.event == :problem, do: 4, else: 3),
      tags: [%{problem: "warning", works: "white_check_mark", test: "bell"}[message.event]]
    }

    link = link(channel, message)
    {URI.to_string(server), if(link, do: Map.put(body, :click, link), else: body)}
  end

  defp request(%{kind: :webhook} = channel, message) do
    line = "#{message.title}. #{message.text}"

    {channel.url,
     %{
       event: message.event,
       app: message.app,
       problem: message.problem,
       title: message.title,
       message: message.text,
       time: DateTime.to_iso8601(message.time),
       link: link(channel, message),
       # What Slack and Discord show
       text: line,
       content: line
     }}
  end

  # That of another device would be of no use on a phone
  defp link(%{page: page}, message) when is_binary(page) do
    if URI.parse(page).host not in ["localhost", "127.0.0.1", "::1"], do: page <> message.path
  end

  defp link(_channel, _message), do: nil
end
