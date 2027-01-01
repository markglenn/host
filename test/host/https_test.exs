defmodule Host.HttpsTest do
  use Host.DataCase, async: false

  alias Host.Https
  alias Host.Https.Certificate
  alias Host.Https.Network
  alias Host.Https.Provider
  alias Host.Https.Server

  @name "host.example.com"

  setup do
    config = Application.fetch_env!(:host, Https)
    File.rm_rf!(config[:dir])
    lookup([{127, 0, 0, 1}])

    on_exit(fn ->
      Application.put_env(:host, Https, config)
      File.rm_rf!(config[:dir])
    end)

    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)

    Https.subscribe()
    %{dir: config[:dir], port: port}
  end

  defp lookup(ips) do
    config = Application.fetch_env!(:host, Https)
    Application.put_env(:host, Https, Keyword.put(config, :lookup, fn _name -> ips end))
  end

  defp params(port, token \\ "right") do
    %{
      "name" => " Host.Example.com ",
      "port" => to_string(port),
      "provider" => "cloudflare",
      "variables" => %{"CF_DNS_API_TOKEN" => token}
    }
  end

  defp wait do
    case Https.status() do
      %{step: nil} = status ->
        status

      _ ->
        assert_receive :https_changed, 5_000
        wait()
    end
  end

  # The names in the certificate that Host answers with
  defp served(port) do
    with {:ok, socket} <-
           :ssl.connect({127, 0, 0, 1}, port, [verify: :verify_none, active: false], 2_000) do
      {:ok, der} = :ssl.peercert(socket)
      :ok = :ssl.send(socket, "GET /settings/about HTTP/1.1\r\nhost: #{@name}\r\n\r\n")
      {:ok, answer} = :ssl.recv(socket, 0, 5_000)
      :ssl.close(socket)
      {der, to_string(answer)}
    end
  end

  test "gets a certificate and opens Host with it", %{port: port, dir: dir} do
    start_supervised!(Server)
    assert :ok = Https.turn_on(params(port))
    assert %{running: true, error: nil} = wait()

    assert {der, "HTTP/1.1 200" <> _} = served(port)
    assert :public_key.pkix_verify_hostname(der, dns_id: to_charlist(@name))

    assert %{name: @name, port: ^port, ip: "127.0.0.1"} = Https.get()
    assert DateTime.diff(Https.valid_until(Https.get()), DateTime.utc_now(), :day) in 88..90

    # The key isn't in the arguments, and nobody else can read the folder
    calls = File.read!(Path.join(dir, "calls"))
    assert calls =~ "--env CF_DNS_API_TOKEN"
    refute calls =~ "right"
    assert Bitwise.band(File.stat!(Path.join(dir, @name)).mode, 0o777) == 0o700
  end

  test "starts again with the certificate that it has", %{port: port, dir: dir} do
    start_supervised!(Server)
    Https.turn_on(params(port))
    wait()
    stop_supervised!(Server)
    assert {:error, _} = served(port)

    # Also when the name can't be looked up
    lookup([])
    start_supervised!(Server)
    assert %{running: true} = Https.status()
    assert {_der, "HTTP/1.1 200" <> _} = served(port)

    assert dir |> Path.join("calls") |> File.read!() |> String.split("\n", trim: true) |> length() ==
             1
  end

  test "renews a certificate that is halfway", %{port: port, dir: dir} do
    Https.put(%Https{name: @name, provider: "cloudflare", port: port, variables: %{"A" => "b"}})
    folder = Path.join([dir, @name, "certificates"])
    File.mkdir_p!(folder)

    # From 60 days ago until 30 days from now
    time = fn days ->
      DateTime.utc_now() |> DateTime.add(days, :day) |> Calendar.strftime("%Y%m%d%H%M%SZ")
    end

    {_, 0} =
      System.cmd(
        "openssl",
        ~w(req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=old) ++
          ["-not_before", time.(-60), "-not_after", time.(30)] ++
          ["-keyout", Path.join(folder, "host.key"), "-out", Path.join(folder, "host.crt")],
        stderr_to_stdout: true
      )

    start_supervised!(Server)
    # It works with the old one in the meantime. One message for the listener, and
    # two for the start and end of renewing.
    for _ <- 1..3, do: assert_receive(:https_changed, 5_000)
    assert %{running: true, error: nil} = Https.status()
    assert DateTime.diff(Certificate.expires(@name).until, DateTime.utc_now(), :day) > 80
    {der, _answer} = served(port)
    assert :public_key.pkix_verify_hostname(der, dns_id: to_charlist(@name))
  end

  @tag :capture_log
  test "says what is wrong, and can try again", %{port: port} do
    start_supervised!(Server)
    Https.turn_on(params(port, "wrong"))
    assert %{running: false, error: "host.example.com: dns01: Invalid access token"} = wait()
    assert {:error, _} = served(port)

    Https.turn_on(params(port))
    assert %{running: true, error: nil} = wait()
  end

  @tag :capture_log
  test "only opens on an address of this machine at home", %{port: port, dir: dir} do
    start_supervised!(Server)

    for {ip, text} <- [{{93, 184, 215, 14}, "on the internet"}, {{10, 99, 98, 97}, "isn't this"}] do
      lookup([ip])
      Https.turn_on(params(port))
      assert %{running: false, error: error} = wait()
      assert error =~ text
    end

    refute File.exists?(Path.join(dir, "calls"))
  end

  @tag :capture_log
  test "says when the port is taken", %{port: port} do
    {:ok, socket} = :gen_tcp.listen(port, ip: {127, 0, 0, 1})
    start_supervised!(Server)
    Https.turn_on(params(port))
    assert %{running: false, error: "Another program already uses port" <> _} = wait()

    # By itself, when it is free
    :gen_tcp.close(socket)
    send(Server, :look)
    assert %{running: true, error: nil} = Https.status()
  end

  test "turns off", %{port: port} do
    start_supervised!(Server)
    Https.turn_on(params(port))
    wait()
    assert :ok = Https.turn_off()
    assert Https.get() == nil
    assert %{running: false} = Https.status()
    assert {:error, _} = served(port)
  end

  test "checks what was filled in" do
    for {change, text} <- [
          {%{"name" => "host"}, "whole name"},
          {%{"name" => "../../etc.com"}, "whole name"},
          {%{"name" => "host.lan"}, "no public certificates for .lan"},
          {%{"name" => "192.168.1.20"}, "not an IP address"},
          {%{"port" => "70000"}, "port"},
          {%{"variables" => %{}}, "API token"},
          {%{"provider" => "nope"}, "Choose where"},
          {%{"provider" => "other", "code" => "exec", "variables" => %{"other" => "A=b"}},
           "code"},
          {%{"provider" => "other", "code" => "--x", "variables" => %{"other" => "A=b"}}, "code"},
          {%{"provider" => "other", "code" => "vultr", "variables" => %{"other" => "a b"}},
           "NAME="}
        ] do
      assert {:error, message} = Https.turn_on(Map.merge(params(443), change))
      assert message =~ text
    end
  end

  test "keeps the key when it isn't filled in again", %{port: port} do
    start_supervised!(Server)
    Https.turn_on(params(port))
    wait()
    assert :ok = Https.turn_on(params(port, ""))
    assert %{running: true} = wait()
    assert Https.get().variables == %{"CF_DNS_API_TOKEN" => "right"}
  end

  test "only allows pages of its own address" do
    Https.put(%Https{name: @name, provider: "cloudflare", port: 5443})
    allowed? = &HostWeb.Origin.allowed?(URI.parse(&1), ["localhost"])

    assert allowed?.("http://localhost:5000")
    assert allowed?.("https://host.example.com:5443")
    # An app on another port
    refute allowed?.("http://host.example.com:8096")
    refute allowed?.("https://host.example.com:8096")
    refute allowed?.("https://example.com")
  end

  test "knows which addresses are private" do
    for ip <- [
          {10, 0, 0, 1},
          {172, 31, 0, 1},
          {192, 168, 1, 1},
          {100, 64, 0, 1},
          {100, 127, 0, 1}
        ],
        do: assert(Network.private?(ip))

    for ip <- [{172, 32, 0, 1}, {100, 63, 0, 1}, {100, 128, 0, 1}, {8, 8, 8, 8}, {0, 0, 0, 0}],
        do: refute(Network.private?(ip))
  end

  test "reads the variables of another provider" do
    assert Provider.parse_variables("A_KEY = x=y \n\nB=2") ==
             {:ok, %{"A_KEY" => "x=y", "B" => "2"}}

    assert {:error, _} = Provider.parse_variables("LEGO_SERVER=https://example.com")
    assert {:error, _} = Provider.parse_variables("PATH/x=1")
  end
end
