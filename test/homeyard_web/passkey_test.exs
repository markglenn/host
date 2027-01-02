defmodule HomeyardWeb.PasskeyTest do
  use HomeyardWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Homeyard.Https
  alias Homeyard.Login
  alias Homeyard.Login.Passkey
  alias Homeyard.PasskeyDevice
  alias HomeyardWeb.Origin

  @password "correct horse"
  @origin "https://homeyard.example.com"

  setup do
    Https.put(%Https{name: "homeyard.example.com", provider: "desec", variables: %{}})
  end

  # Through Caddy
  defp https(conn),
    do: %{conn | host: "homeyard.example.com"} |> put_req_header("x-forwarded-proto", "https")

  defp new_browser, do: https(build_conn())

  defp add_passkey(name \\ "Phone") do
    {challenge, options} = Passkey.new(@origin)
    {passkey, response} = PasskeyDevice.create(options, @origin)
    :ok = Passkey.add(name, response, challenge)
    passkey
  end

  # The browser that asked for it, and what it got
  defp ask(conn) do
    conn = post(conn, ~p"/login/passkey")
    {conn, json_response(conn, 200)}
  end

  defp answer(conn, response),
    do: conn |> recycle() |> https() |> post(~p"/login", %{passkey: Jason.encode!(response)})

  defp log_in_with(passkey) do
    {conn, options} = ask(new_browser())
    answer(conn, PasskeyDevice.use(passkey, options, @origin))
  end

  defp open?(conn),
    do: conn |> recycle() |> https() |> get(~p"/") |> Map.fetch!(:status) == 200

  test "adds one after the password, logs in with it, and removes it", %{conn: conn} do
    {:ok, view, _html} = live(https(conn), "#{@origin}/settings/login")
    view |> element("button", "Add a passkey") |> render_click()

    view |> form("#passkey-form", %{name: " Phone ", password: "wrong"}) |> render_submit()
    assert has_element?(view, "#passkey-settings [role=alert]", "isn't right")
    view |> form("#passkey-form", %{name: " ", password: @password}) |> render_submit()
    assert has_element?(view, "#passkey-settings [role=alert]", "Fill in a name")
    view |> form("#passkey-form", %{name: " Phone ", password: @password}) |> render_submit()

    [json] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#passkey-create")
      |> LazyHTML.attribute("data-options")

    options = Jason.decode!(json, keys: :atoms)
    assert options.rp.id == "homeyard.example.com"
    assert options.authenticatorSelection.userVerification == "required"
    {passkey, response} = PasskeyDevice.create(options, @origin)
    view |> with_target("#passkey-settings") |> render_hook("created", response)
    assert has_element?(view, "#passkeys li", "Not used yet")
    assert [%{name: "Phone", host: "homeyard.example.com", id: id}] = Passkey.list()

    # The same device doesn't make a second one
    {_challenge, options} = Passkey.new(@origin)
    assert [%{id: ^id}] = options.excludeCredentials

    assert new_browser() |> get(~p"/login") |> html_response(200) =~ "Use a passkey"
    browser = log_in_with(passkey)
    assert redirected_to(browser) == "/"
    assert open?(browser)

    {:ok, view, _html} = live(https(conn), "#{@origin}/settings/login")
    assert has_element?(view, "#passkeys li", "Last used")
    view |> element("#passkeys button", "Remove") |> render_click()
    refute has_element?(view, "#passkeys")

    # Only the browser that used it is logged out
    refute open?(browser)
    assert conn |> https() |> get(~p"/") |> html_response(200)
    refute new_browser() |> get(~p"/login") |> html_response(200) =~ "Use a passkey"
    assert new_browser() |> post(~p"/login/passkey") |> json_response(404)
  end

  test "a browser can remove the passkey that it used, and stays logged in" do
    browser = add_passkey() |> log_in_with() |> recycle() |> https()
    {:ok, view, _html} = live(browser, "#{@origin}/settings/login")
    assert has_element?(view, "#passkeys li", "Used by this browser")
    view |> element("#passkeys button", "Remove") |> render_click()
    refute has_element?(view, "#passkeys")
    assert open?(browser)
  end

  test "can only be added after the password", %{conn: conn} do
    {:ok, view, _html} = live(https(conn), "#{@origin}/settings/login")
    {_challenge, options} = Passkey.new(@origin)
    {_passkey, response} = PasskeyDevice.create(options, @origin)
    view |> with_target("#passkey-settings") |> render_hook("created", response)
    assert Passkey.list() == []
  end

  test "an answer works once, and only in the browser that asked" do
    passkey = add_passkey()
    {conn, options} = ask(new_browser())
    response = PasskeyDevice.use(passkey, options, @origin)

    assert new_browser() |> answer(response) |> html_response(422) =~ "took too long"
    {other, _options} = ask(new_browser())
    assert other |> answer(response) |> html_response(422) =~ "didn&#39;t work"

    assert conn |> answer(response) |> redirected_to() == "/"
    # Also with the cookie from before
    assert conn |> answer(response) |> html_response(422) =~ "took too long"
  end

  test "refuses answers that aren't right" do
    passkey = add_passkey()

    refused = fn change ->
      {conn, options} = ask(new_browser())
      conn |> answer(change.(options)) |> html_response(422)
    end

    # An app with HTTPS on another port of the same name
    assert refused.(&PasskeyDevice.use(passkey, &1, @origin <> ":8443")) =~ "didn&#39;t work"
    # A device that wasn't unlocked
    assert refused.(&PasskeyDevice.use(passkey, &1, @origin, unlocked: false)) =~
             "didn&#39;t work"

    # Another key with the same id
    {_, private} = :crypto.generate_key(:ecdh, :secp256r1)

    assert refused.(&PasskeyDevice.use(%{passkey | private: private}, &1, @origin)) =~
             "didn&#39;t work"

    unknown = %{passkey | id: "unknown"}
    assert refused.(&PasskeyDevice.use(unknown, &1, @origin)) =~ "have that passkey"
    assert refused.(fn _options -> %{"id" => 1} end) =~ "didn&#39;t work"
    assert refused.(fn _options -> [] end) =~ "didn&#39;t work"

    assert passkey |> log_in_with() |> redirected_to() == "/"
  end

  test "isn't saved when the device wasn't unlocked, or for another page" do
    for {origin, opts} <- [{@origin, [unlocked: false]}, {@origin <> ":8443", []}] do
      {challenge, options} = Passkey.new(@origin)
      {_passkey, response} = PasskeyDevice.create(options, origin, opts)

      assert {:error, "The passkey can't be used" <> _} =
               Passkey.add("Phone", response, challenge)
    end

    assert Passkey.list() == []
  end

  test "stays when the password is changed, and goes when it was forgotten", %{conn: conn} do
    passkey = add_passkey()
    browser = log_in_with(passkey)
    id = Login.visit(get_session(conn, :login))
    :ok = Login.change_password(id, @password, "battery staple", "battery staple")
    refute open?(browser)
    assert passkey |> log_in_with() |> redirected_to() == "/"

    path = Path.join(System.tmp_dir!(), "reset-password-#{System.unique_integer([:positive])}")
    File.touch!(path)
    ExUnit.CaptureIO.capture_io(fn -> Login.reset_on_request(path) end)
    assert Passkey.list() == []
  end

  test "says what is needed on an address without HTTPS", %{conn: conn} do
    add_passkey()
    {:ok, view, _html} = live(conn, ~p"/settings/login")
    assert has_element?(view, "#no-passkeys-here a", "HTTPS")
    refute has_element?(view, "button", "Add a passkey")
    assert has_element?(view, "#passkeys li", "Only works on homeyard.example.com")
    refute build_conn() |> get(~p"/login") |> html_response(200) =~ "Use a passkey"
  end

  test "only pages of Homeyard itself can have them" do
    port = HomeyardWeb.Endpoint.config(:http)[:port]
    origin = &Origin.for_passkeys(URI.parse(&1))
    assert origin.(@origin <> "/settings") == @origin
    assert origin.("http://localhost:#{port}/") == "http://localhost:#{port}"

    for url <- [
          "https://homeyard.example.com:8443",
          "http://homeyard.example.com",
          "https://other.example.com",
          "http://localhost:#{port + 1}",
          "http://127.0.0.1:#{port}"
        ] do
      assert origin.(url) == nil
    end
  end
end
