defmodule HomeyardWeb.LoginTest do
  use HomeyardWeb.ConnCase

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Homeyard.Login
  alias Homeyard.Repo

  @password "correct horse"

  # A browser that was closed, or that visits Homeyard after a restart
  defp reopen(conn), do: build_conn() |> Plug.Test.recycle_cookies(conn)

  describe "without a login" do
    @describetag :logged_out

    test "every page leads to the login page", %{conn: conn} do
      for %{verb: :get, path: path} <- HomeyardWeb.Router.__routes__(), path != "/login" do
        path = Regex.replace(~r/:\w+/, path, "x")
        assert conn |> get(path) |> redirected_to() == "/login"
      end
    end

    test "the first visit chooses the password, and stays logged in", %{conn: conn} do
      conn = get(conn, ~p"/settings/clock")
      conn = get(conn, ~p"/login")
      html = html_response(conn, 200)
      assert html =~ "Choose a password"
      refute html =~ ~s(name="user-token" content)

      wrong = %{password: @password, password_confirmation: "other"}
      assert conn |> post(~p"/login", wrong) |> html_response(422) =~ "aren&#39;t the same"
      short = %{password: "short", password_confirmation: "short"}
      assert conn |> post(~p"/login", short) |> html_response(422) =~ "at least 8"
      refute Login.password?()

      conn =
        post(conn, ~p"/login", %{password: @password, password_confirmation: @password})

      # Where the visit started
      assert redirected_to(conn) == "/settings/clock"
      assert %{max_age: max_age} = cookie = conn.resp_cookies["_homeyard_key"]
      assert max_age > 90 * 24 * 60 * 60
      refute cookie[:secure]
      # Scripts can't read it, which is the default
      refute cookie[:http_only] == false

      conn = conn |> reopen() |> get(~p"/")
      assert html_response(conn, 200) =~ ~s(name="user-token" content)
      assert conn.resp_cookies["_homeyard_key"]
      assert conn |> get(~p"/login") |> redirected_to() == "/"
    end

    test "the first visit is guided, unless there are apps already", %{conn: conn} do
      choose = fn ->
        conn =
          conn
          |> get(~p"/")
          |> post(~p"/login", %{
            password: @password,
            password_confirmation: @password
          })

        redirected_to(conn)
      end

      assert choose.() == "/welcome"

      # The password was forgotten
      Repo.delete_all(Homeyard.Settings)
      dir = Application.fetch_env!(:homeyard, Homeyard.Apps)[:data_dir]
      on_exit(fn -> File.rm_rf!(dir) end)
      File.mkdir_p!(dir)
      File.cp_r!("test/support/catalog/working", Path.join(dir, "working"))
      refute Login.password?()
      assert choose.() == "/"
    end

    test "the password can only be chosen once", %{conn: conn} do
      {:ok, _token} = Login.set_up(@password, @password)
      other = %{password: "another one", password_confirmation: "another one"}
      assert conn |> post(~p"/login", other) |> html_response(422) =~ "already has a password"
      assert {:ok, _token} = Login.log_in(@password, :test)
    end

    test "limits wrong passwords of each visitor", %{conn: conn} do
      {:ok, _token} = Login.set_up(@password, @password)
      from = fn ip -> put_req_header(conn, "x-forwarded-for", ip) end

      for _ <- 1..10 do
        conn = post(from.("192.168.7.1"), ~p"/login", %{password: "wrong"})
        assert html_response(conn, 422) =~ "isn&#39;t right"
      end

      # Now also with the right one
      conn = post(from.("192.168.7.1"), ~p"/login", %{password: @password})
      assert html_response(conn, 422) =~ "Too many wrong passwords"

      conn = post(from.("192.168.7.2"), ~p"/login", %{password: @password})
      assert redirected_to(conn) == "/"
    end

    test "only Caddy can tell the address of a visitor", %{conn: conn} do
      conn = put_req_header(conn, "x-forwarded-for", "192.168.7.3")
      assert HomeyardWeb.Auth.visitor(conn) == {192, 168, 7, 3}
      assert HomeyardWeb.Auth.visitor(%{conn | remote_ip: {192, 168, 7, 9}}) == {192, 168, 7, 9}
    end

    test "the cookie is only for HTTPS when Homeyard is opened with it", %{conn: conn} do
      {:ok, _token} = Login.set_up(@password, @password)

      conn =
        conn
        |> put_req_header("x-forwarded-proto", "https")
        |> post(~p"/login", %{password: @password})

      assert conn.resp_cookies["_homeyard_key"].secure
    end

    test "needs the token of the form", %{conn: conn} do
      assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
        conn
        |> put_private(:plug_skip_csrf_protection, false)
        |> post(~p"/login", %{password: @password})
      end
    end
  end

  test "logs out, also in pages that are open", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings/login")
    other = log_in(build_conn())

    id = Login.visit(get_session(conn, :login))
    HomeyardWeb.Endpoint.subscribe(Login.topic(id))
    assert has_element?(view, ~s(a[data-method="delete"]), "Log out")

    assert conn |> delete(~p"/login") |> redirected_to() == "/login"
    assert_receive %{event: "disconnect"}

    # The cookie from before doesn't work anymore
    assert conn |> get(~p"/") |> redirected_to() == "/login"
    assert other |> get(~p"/") |> html_response(200)
  end

  test "logs out everywhere", %{conn: conn} do
    other = log_in(build_conn())
    delete(conn, ~p"/login?everywhere=true")
    assert other |> get(~p"/") |> redirected_to() == "/login"
  end

  test "a page that reconnects after its login ended goes to the login page", %{conn: conn} do
    page = get(conn, ~p"/")
    Login.log_out_everywhere()
    assert {:error, {:redirect, %{to: "/login"}}} = live(page)
  end

  test "ends when Homeyard wasn't opened for long", %{conn: conn} do
    visited = fn days ->
      Repo.update_all(Login, set: [used_at: DateTime.add(DateTime.utc_now(:second), -days, :day)])
    end

    visited.(89)
    assert conn |> get(~p"/") |> html_response(200)
    # Which counts from that visit
    assert Repo.exists?(where(Login, [l], l.used_at > ago(1, "minute")))

    visited.(91)
    assert conn |> get(~p"/") |> redirected_to() == "/login"
  end

  test "changes the password", %{conn: conn} do
    other = log_in(build_conn())
    {:ok, view, _html} = live(conn, ~p"/settings/login")
    form = %{password: "wrong", new_password: "battery staple", password_confirmation: "no"}

    view |> element("main form") |> render_submit(form)
    assert has_element?(view, "main [role=alert]", "aren't the same")
    form = %{form | password_confirmation: "battery staple"}
    view |> element("main form") |> render_submit(form)
    assert has_element?(view, "main [role=alert]", "isn't right")
    view |> element("main form") |> render_submit(%{form | password: @password})
    assert has_element?(view, "main [role=status]", "The password is changed")

    assert conn |> get(~p"/") |> html_response(200)
    assert other |> get(~p"/") |> redirected_to() == "/login"
    assert {:error, _} = Login.log_in(@password, :test)
    assert {:ok, _} = Login.log_in("battery staple", :test)
  end

  @tag :tmp_dir
  test "a file removes a password that was forgotten", %{conn: conn, tmp_dir: dir} do
    path = Path.join(dir, "reset-password")
    assert :ignore = Login.reset_on_request(path)
    assert Login.password?()

    File.touch!(path)

    ExUnit.CaptureIO.capture_io(fn ->
      assert :ignore = Login.reset_on_request(path)
    end)

    refute File.exists?(path)
    refute Login.password?()
    assert conn |> get(~p"/") |> redirected_to() == "/login"
  end
end
