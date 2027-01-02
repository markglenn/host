defmodule HomeyardWeb.Auth do
  @moduledoc """
  Only lets browsers in that are logged in, and sends others to the login page.

  It is a plug for pages, and a LiveView hook for their connections. `HomeyardWeb.UserSocket`
  checks the token that pages get from here.
  """
  @behaviour Plug

  import Plug.Conn

  alias Homeyard.Login

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    token = get_session(conn, :login)

    if id = Login.visit(token) do
      conn
      |> assign(:user_token, Phoenix.Token.sign(conn, "user socket", id))
      # Sends the cookie again, so it only expires when Homeyard isn't used
      |> put_session(:login, token)
    else
      conn |> remember_page() |> Phoenix.Controller.redirect(to: "/login") |> halt()
    end
  end

  # Images have no format
  defp remember_page(%{method: "GET"} = conn) do
    if Phoenix.Controller.get_format(conn) == "html",
      do: put_session(conn, :return_to, "/" <> Enum.join(conn.path_info, "/")),
      else: conn
  end

  defp remember_page(conn), do: conn

  def on_mount(:default, _params, session, socket) do
    if id = Login.visit(session["login"]),
      do: {:cont, Phoenix.Component.assign(socket, :login_id, id)},
      else: {:halt, Phoenix.LiveView.redirect(socket, to: "/login")}
  end

  @doc """
  Puts a new login in the session of the browser.
  """
  @spec log_in(Plug.Conn.t(), String.t()) :: Plug.Conn.t()
  def log_in(conn, token) do
    conn
    |> log_out()
    |> put_session(:login, token)
    # Closes the LiveViews of this login when it ends
    |> put_session(:live_socket_id, Login.topic(Login.visit(token)))
  end

  @spec log_out(Plug.Conn.t()) :: Plug.Conn.t()
  def log_out(conn) do
    Plug.CSRFProtection.delete_csrf_token()
    conn |> configure_session(renew: true) |> clear_session()
  end

  @doc """
  Who to count wrong passwords for.

  Visitors that come through Caddy have the address of this machine, and Caddy tells
  their real one. A whole IPv6 network counts as one, as a device can use all of it.
  """
  @spec visitor(Plug.Conn.t()) :: :inet.ip_address()
  def visitor(conn) do
    with true <- this_machine?(conn.remote_ip),
         [_ | _] = forwarded <- get_req_header(conn, "x-forwarded-for"),
         address = forwarded |> List.last() |> String.split(",") |> List.last() |> String.trim(),
         {:ok, ip} <- :inet.parse_address(to_charlist(address)) do
      group(ip)
    else
      _ -> group(conn.remote_ip)
    end
  end

  defp this_machine?({127, _, _, _}), do: true
  defp this_machine?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp this_machine?({0, 0, 0, 0, 0, 0xFFFF, high, _}) when div(high, 256) == 127, do: true
  # Caddy uses the address that Homeyard listens on
  defp this_machine?(ip), do: ip == (HomeyardWeb.Endpoint.config(:http) || [])[:ip]

  defp group({0, 0, 0, 0, 0, 0xFFFF, _, _} = ip), do: :inet.ipv4_mapped_ipv6_address(ip)
  defp group({a, b, c, d, _, _, _, _}), do: {a, b, c, d, 0, 0, 0, 0}
  defp group(ip), do: ip
end
