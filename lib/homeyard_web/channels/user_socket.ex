defmodule HomeyardWeb.UserSocket do
  use Phoenix.Socket

  # A Socket handler
  #
  # It's possible to control the websocket connection and
  # assign values that can be accessed by your channel topics.

  ## Channels
  # Uncomment the following line to define a "room:*" topic
  # pointing to the `HomeyardWeb.RoomChannel`:
  #
  # channel "room:*", HomeyardWeb.RoomChannel
  #
  # To create a channel file, use the mix task:
  #
  #     mix phx.gen.channel Room
  #
  # See the [`Channels guide`](https://hexdocs.pm/phoenix/channels.html)
  # for further details.

  channel "terminal:*", HomeyardWeb.TerminalSessionChannel

  # Only pages have a token, and only those who are logged in can open them. It lasts as
  # long as the login, as a page that stays open must be able to reconnect.
  @impl true
  def connect(%{"token" => token}, socket, _connect_info) do
    with {:ok, login_id} <- Phoenix.Token.verify(socket, "user socket", token, max_age: :infinity),
         true <- Homeyard.Login.active?(login_id) do
      {:ok, assign(socket, :login_id, login_id)}
    else
      _ -> :error
    end
  end

  def connect(_params, _socket, _connect_info), do: :error

  # Closes the connection when the login ends
  @impl true
  def id(socket), do: Homeyard.Login.topic(socket.assigns.login_id)
end
