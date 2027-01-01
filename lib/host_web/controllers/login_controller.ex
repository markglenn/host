defmodule HostWeb.LoginController do
  use HostWeb, :controller

  alias Host.Login
  alias HostWeb.Auth

  def show(conn, _params) do
    if Login.visit(get_session(conn, :login)),
      do: redirect(conn, to: ~p"/"),
      else: page(conn, nil)
  end

  # The first visit chooses the password
  def create(conn, %{"password" => password, "password_confirmation" => confirmation})
      when is_binary(password) and is_binary(confirmation),
      do: finish(conn, Login.set_up(password, confirmation))

  def create(conn, %{"password" => password}) when is_binary(password),
    do: finish(conn, Login.log_in(password, Auth.visitor(conn)))

  def create(conn, _params), do: page(conn, "Enter a password")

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
      page_title: if(set_up, do: "Choose a password", else: "Log in")
    )
  end
end
