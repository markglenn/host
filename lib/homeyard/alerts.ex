defmodule Homeyard.Alerts do
  @moduledoc """
  Sends a message when a container has a problem, and when it works again.

  `Homeyard.Alerts.Watcher` finds the problems. They are kept as a history, also when no
  messages are sent.
  """

  require Logger

  alias Homeyard.Alerts.Alert
  alias Homeyard.Alerts.Channel
  alias Homeyard.Settings
  alias Phoenix.PubSub

  @channel "alerts"
  @history "alerts_history"
  @error "alerts_error"
  @topic "alerts"
  @keep 50

  @doc """
  Broadcasts `:alerts_changed` when there is something new in the history.
  """
  @spec subscribe() :: :ok | {:error, term()}
  def subscribe, do: PubSub.subscribe(Homeyard.PubSub, @topic)

  @doc """
  Where messages are sent to, or `nil` when they aren't.
  """
  @spec channel() :: Channel.t() | nil
  def channel do
    with json when json != nil <- Settings.get(@channel),
         {:ok, %{"kind" => kind, "url" => url, "token" => token} = saved} <- Jason.decode(json),
         kind when kind in ["ntfy", "webhook"] <- kind do
      %Channel{
        kind: if(kind == "ntfy", do: :ntfy, else: :webhook),
        url: url,
        token: token,
        page: saved["page"]
      }
    else
      _ -> nil
    end
  end

  @doc """
  Checks and saves where messages are sent to.

  Without a token, the one that was saved is kept, but not for another server.
  """
  @spec put_channel(Channel.t() | nil) :: :ok | {:error, String.t()}
  def put_channel(nil) do
    Settings.put(@error, "")
    Settings.put(@channel, "", log: false)
  end

  def put_channel(channel) do
    with {:ok, channel} <- Channel.check(channel) do
      token = if channel.token == "", do: kept_token(channel), else: channel.token
      json = Jason.encode!(%{Map.from_struct(channel) | token: token})
      Settings.put(@error, "")
      Settings.put(@channel, json, log: false)
    end
  end

  defp kept_token(%{url: url}) do
    case channel() do
      %{url: saved, token: token} -> if server(saved) == server(url), do: token, else: ""
      nil -> ""
    end
  end

  defp server(url) do
    uri = URI.parse(url)
    {uri.scheme, uri.host, uri.port}
  end

  @doc """
  Sends a message to see whether that works.
  """
  @spec test() :: :ok | {:error, String.t()}
  def test do
    case channel() do
      nil ->
        {:error, "Save where to send messages first"}

      channel ->
        result =
          Channel.send(channel, %{
            event: :test,
            title: "Alerts of Homeyard work",
            text: "You get a message like this when an app has a problem.",
            app: nil,
            problem: nil,
            path: "/manage",
            time: DateTime.utc_now()
          })

        put_result(result)
        result
    end
  end

  @doc """
  The last problems, newest first.
  """
  @spec list() :: [Alert.t()]
  def list do
    with json when json != nil <- Settings.get(@history),
         {:ok, alerts} when is_list(alerts) <- Jason.decode(json) do
      alerts |> Enum.map(&Alert.new/1) |> Enum.reject(&is_nil/1)
    else
      _ -> []
    end
  end

  @doc """
  Why the last message couldn't be sent, or `nil` when it was.
  """
  @spec error() :: String.t() | nil
  def error do
    error = Settings.get(@error)
    if error != "", do: error
  end

  @doc """
  Keeps an alert that started or ended.
  """
  @spec save(Alert.t()) :: :ok
  def save(alert) do
    alerts = list()

    alerts =
      if Enum.any?(alerts, &(&1.id == alert.id)),
        do: Enum.map(alerts, &if(&1.id == alert.id, do: alert, else: &1)),
        else: [alert | alerts]

    Settings.put(@history, alerts |> Enum.take(@keep) |> Jason.encode!())
    broadcast()
  end

  @doc """
  Sends the message of an alert, and tries again after each of the `waits`, in
  milliseconds.
  """
  @spec deliver({:started | :ended, Alert.t()}, [non_neg_integer()]) ::
          :ok | {:error, String.t()}
  def deliver(event, waits) do
    message = message(event)

    case channel() do
      nil ->
        :ok

      channel ->
        case {Channel.send(channel, message), waits} do
          {{:error, _reason}, [wait | waits]} ->
            Process.sleep(wait)
            deliver(event, waits)

          {result, _waits} ->
            with {:error, reason} <- result,
                 do: Logger.warning("Couldn't send an alert: #{reason}")

            put_result(result)
            result
        end
    end
  end

  defp message({:started, alert}) do
    message(alert, :problem, Alert.title(alert), Alert.text(alert), alert.started_at)
  end

  defp message({:ended, alert}) do
    text = "The problem lasted #{Alert.duration(alert)}."
    message(alert, :works, "#{alert.name} works again", text, alert.ended_at)
  end

  defp message(alert, event, title, text, time) do
    %{
      event: event,
      title: title,
      text: text,
      app: alert.name,
      problem: alert.problem,
      path: "/manage/#{alert.container_id}",
      time: time
    }
  end

  defp put_result(result) do
    Settings.put(@error, if(result == :ok, do: "", else: elem(result, 1)))
    broadcast()
  end

  defp broadcast, do: PubSub.broadcast(Homeyard.PubSub, @topic, :alerts_changed)
end
