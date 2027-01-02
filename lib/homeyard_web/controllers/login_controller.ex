defmodule HomeyardWeb.LoginController do
  use HomeyardWeb, :controller

  alias Homeyard.Apps
  alias Homeyard.Login
  alias Homeyard.Login.Passkey
  alias HomeyardWeb.Auth
  alias HomeyardWeb.Origin

  def show(conn, _params) do
    if Login.visit(get_session(conn, :login)),
      do: redirect(conn, to: ~p"/"),
      else: page(conn, nil)
  end

  # The first visit chooses the password
  def create(conn, %{"password" => password, "password_confirmation" => confirmation})
      when is_binary(password) and is_binary(confirmation) do
    result = Login.set_up(password, confirmation)

    if match?({:ok, _token}, result) and get_session(conn, :return_to) in [nil, "/"] and new?(),
      do: conn |> put_session(:return_to, ~p"/welcome") |> finish(result),
      else: finish(conn, result)
  end

  def create(conn, %{"password" => password}) when is_binary(password),
    do: finish(conn, Login.log_in(password, Auth.visitor(conn)))

  def create(conn, %{"passkey" => json}) when is_binary(json) do
    response =
      case Jason.decode(json) do
        {:ok, %{} = response} -> response
        _ -> %{}
      end

    result = Login.log_in_with_passkey(response, get_session(conn, :passkey))
    conn |> delete_session(:passkey) |> finish(result)
  end

  def create(conn, _params), do: page(conn, "Enter a password")

  # What the browser needs to ask for a passkey
  def passkey(conn, _params) do
    if origin = passkey_origin(conn) do
      {key, options} = Passkey.request(origin)
      conn |> put_session(:passkey, key) |> json(options)
    else
      conn |> put_status(404) |> json(%{})
    end
  end

  # Someone who forgot the password can have apps already
  defp new?, do: Apps.list_installed() == [] and Apps.list_adopted() == []

  def delete(conn, params) do
    if id = Login.visit(get_session(conn, :login)) do
      if params["everywhere"], do: Login.log_out_everywhere(), else: Login.log_out(id)
    end

    conn |> Auth.log_out() |> redirect(to: ~p"/login")
  end

  defp finish(conn, {:ok, token}) do
    to = get_session(conn, :return_to) || ~p"/"
    conn |> Auth.log_in(token) |> redirect(to: to)
  end

  defp finish(conn, {:error, message}), do: page(conn, message)

  defp page(conn, error) do
    set_up = not Login.password?()

    conn
    |> put_status(if error, do: 422, else: 200)
    |> put_layout(html: false)
    |> render(:show,
      error: error,
      set_up: set_up,
      passkey: not set_up and passkey_origin(conn) != nil,
      page_title: if(set_up, do: "Choose a password", else: "Log in")
    )
  end

  # Nil when no passkey can be used here
  defp passkey_origin(conn) do
    origin =
      Origin.for_passkeys(%URI{
        scheme: to_string(conn.scheme),
        host: conn.host,
        port: conn.port
      })

    if origin && Passkey.any?(origin), do: origin
  end
end
