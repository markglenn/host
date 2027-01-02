defmodule Homeyard.HttpsTest do
  use Homeyard.DataCase, async: false

  alias Homeyard.Https
  alias Homeyard.Https.Caddy
  alias Homeyard.Https.Certificate
  alias Homeyard.Https.Network
  alias Homeyard.Https.Provider
  alias Homeyard.Https.Server

  @name "homeyard.example.com"

  setup do
    config = Application.fetch_env!(:homeyard, Https)
    dir = config[:dir]
    # Each test has its own, as a command can still run after its test
    fake = "#{dir}_docker_#{System.unique_integer([:positive])}"
    File.rm_rf!(dir)
    File.mkdir_p!(fake)
    System.put_env("FAKE_DOCKER_DIR", fake)
    certificate(Path.join(fake, "new.crt"), 0, 90)
    lookup([{127, 0, 0, 1}])

    on_exit(fn ->
      Application.put_env(:homeyard, Https, config)
      System.delete_env("FAKE_DOCKER_DIR")
      for path <- [dir, fake], do: File.rm_rf!(path)
    end)

    Https.subscribe()
    %{fake: fake}
  end

  defp lookup(ips) do
    config = Application.fetch_env!(:homeyard, Https)
    Application.put_env(:homeyard, Https, Keyword.put(config, :lookup, fn _name -> ips end))
  end

  defp params(token \\ "right") do
    %{
      "name" => " Homeyard.Example.com ",
      "provider" => "cloudflare",
      "variables" => %{"CF_DNS_API_TOKEN" => token}
    }
  end

  # From some days ago until some days from now
  defp certificate(path, from, until) do
    File.mkdir_p!(Path.dirname(path))
    day = &(Date.utc_today() |> Date.add(&1) |> Date.to_erl())

    %{cert: cert} =
      :public_key.pkix_test_root_cert(~c"test", validity: {day.(from), day.(until)})

    File.write!(path, :public_key.pem_encode([{:Certificate, cert, :not_encrypted}]))
  end

  defp calls(fake, command) do
    path = Path.join(fake, "calls")
    text = if File.exists?(path), do: File.read!(path), else: ""
    text |> String.split("\n") |> Enum.filter(&String.starts_with?(&1, command))
  end

  defp lego(fake), do: calls(fake, "run --rm")
  defp caddy(fake), do: calls(fake, "run --detach")

  defp wait(done?) do
    status = Https.status()

    if done?.(status) do
      status
    else
      assert_receive :https_changed, 5_000
      wait(done?)
    end
  end

  defp wait_until(done?, tries \\ 100) do
    cond do
      done?.() -> :ok
      tries == 0 -> flunk("It didn't happen")
      true -> Process.sleep(30) && wait_until(done?, tries - 1)
    end
  end

  # What Homeyard would do by itself after a while
  defp look, do: send(Server, :look)

  defp turn_on do
    start_supervised!(Server)
    assert :ok = Https.turn_on(params())
    wait(&(&1.step == :starting))
    look()
    wait(& &1.running)
  end

  test "gets a certificate, and starts Caddy with it", %{fake: fake} do
    assert %{running: true, step: nil, error: nil} = turn_on()
    assert %{name: @name, provider: "cloudflare"} = Https.get()
    assert DateTime.diff(Https.valid_until(Https.get()), DateTime.utc_now(), :day) in 88..90

    # The key isn't in the arguments, and nobody else can read the folder
    assert [lego] = lego(fake)
    assert lego =~ "--domains #{@name} --domains *.#{@name} --dns cloudflare"
    assert lego =~ "--env CF_DNS_API_TOKEN"
    refute lego =~ "right"
    dir = Application.fetch_env!(:homeyard, Https)[:dir]
    assert Bitwise.band(File.stat!(Path.join(dir, @name)).mode, 0o777) == 0o700

    assert [caddy] = caddy(fake)

    for part <- ["--network host", "--cap-drop ALL", "--read-only", "/certificates,readonly"],
        do: assert(caddy =~ part)

    refute caddy =~ "CF_DNS"
  end

  test "starts again with what it has", %{fake: fake} do
    turn_on()
    stop_supervised!(Server)
    start_supervised!(Server)
    assert %{error: nil} = wait(& &1.running)
    assert [_] = lego(fake)
    assert [_] = caddy(fake)

    # Someone removed it
    File.rm!(Path.join(fake, "container"))
    look()
    wait(&(&1.step == :starting))
    assert [_, _] = caddy(fake)
    assert [_] = lego(fake)
  end

  test "starts Caddy when it stopped", %{fake: fake} do
    turn_on()
    File.write!(Path.join(fake, "status"), "exited")
    look()
    wait(&(&1.step == :starting))
    assert [_] = calls(fake, "start")
    assert [_] = caddy(fake)
  end

  test "renews a certificate that is halfway, and gives Caddy the new one", %{fake: fake} do
    Https.put(%Https{name: @name, provider: "cloudflare", variables: %{"A" => "b"}})
    certificate(Certificate.files(@name).cert, -60, 30)
    assert Caddy.ensure(@name) == :starting

    start_supervised!(Server)
    wait(&(&1.step == :starting))
    assert DateTime.diff(Certificate.expires(@name).until, DateTime.utc_now(), :day) > 80
    assert [_] = lego(fake)
    assert [_, _] = caddy(fake)
  end

  @tag :capture_log
  test "stays open when renewing fails, and doesn't try that all the time", %{fake: fake} do
    variables = %{"CF_DNS_API_TOKEN" => "wrong"}
    Https.put(%Https{name: @name, provider: "cloudflare", variables: variables})
    certificate(Certificate.files(@name).cert, -60, 30)
    Caddy.ensure(@name)

    start_supervised!(Server)
    assert %{error: "homeyard.example.com: dns01: Invalid access token"} = wait(& &1.running)
    look()
    wait_until(fn -> length(calls(fake, "container inspect")) == 3 end)
    assert %{running: true, error: "homeyard.example.com" <> _} = Https.status()
    assert [_] = lego(fake)
  end

  @tag :capture_log
  test "says what is wrong, and only tries again when asked", %{fake: fake} do
    start_supervised!(Server)
    Https.turn_on(params("wrong"))

    assert %{
             running: false,
             step: nil,
             error: "homeyard.example.com: dns01: Invalid access token"
           } =
             wait(& &1.error)

    look()
    Https.status()
    assert [_] = lego(fake)
    assert [] = caddy(fake)

    Https.turn_on(params())
    assert %{error: nil} = wait(&(&1.step == :starting))
  end

  test "says what is wrong with the name, but doesn't stop for it" do
    lookup([{10, 99, 98, 97}])
    assert %{running: true, error: error} = turn_on()
    assert error =~ "leads to 10.99.98.97, which isn't this machine"

    # Caddy refuses visitors from there
    lookup([{93, 184, 215, 14}])
    look()
    assert %{running: true} = wait(&(&1.error == nil))
  end

  @tag :capture_log
  test "says when a port is taken", %{fake: fake} do
    turn_on()

    error =
      "loading initial config: loading new config: http app module: start: listening on :443: " <>
        "listen tcp :443: bind: address already in use"

    File.write!(
      Path.join(fake, "log"),
      "no json\n" <> Jason.encode!(%{level: "error", msg: error})
    )

    File.write!(Path.join(fake, "status"), "restarting")
    look()

    assert %{running: false, error: "Another program already uses port 443" <> _} =
             wait(& &1.error)

    # By itself, when it is free
    File.rm!(Path.join(fake, "status"))
    look()
    assert %{error: nil} = wait(& &1.running)
  end

  test "only lets visitors from home and Tailscale open Homeyard" do
    text = Caddy.caddyfile(@name, {100, 64, 1, 2})
    assert text =~ "@home remote_ip private_ranges\n"
    assert text =~ "remote_ip 100.64.0.0/10\n\t\tvars {http.request.local.host} 100.64.1.2\n"

    assert text =~ """
           \troute {
           \t\treverse_proxy @home 127.0.0.1:4002
           \t\treverse_proxy @tailscale 127.0.0.1:4002
           \t\trespond "Homeyard only opens from your home network." 403
           \t}
           """

    # Another program on this machine could change the rules with it
    assert text =~ "admin off"
    refute Caddy.caddyfile(@name, nil) =~ "tailscale"
  end

  test "refuses a Docker that hides where visitors come from", %{fake: fake} do
    certificate(Certificate.files(@name).cert, 0, 90)

    for info <- ["Docker Desktop []", ~s(Debian ["name=seccomp","name=rootless"])] do
      File.write!(Path.join(fake, "info"), info)
      assert {:error, "This doesn't work with Docker Desktop" <> _} = Caddy.ensure(@name)
    end

    assert caddy(fake) == []
  end

  @tag :capture_log
  test "turns off, also when Docker can't do that right away", %{fake: fake} do
    turn_on()
    File.write!(Path.join(fake, "broken"), "")
    assert :ok = Https.turn_off()
    assert Https.get() == nil
    assert %{running: false, step: nil} = Https.status()
    wait_until(fn -> length(calls(fake, "rm --force homeyard-caddy")) == 2 end)
    assert File.exists?(Path.join(fake, "container"))

    File.rm!(Path.join(fake, "broken"))
    look()
    wait_until(fn -> not File.exists?(Path.join(fake, "container")) end)
  end

  @tag :capture_log
  test "doesn't wait for lego to turn off", %{fake: fake} do
    File.write!(Path.join(fake, "slow"), "")
    start_supervised!(Server)
    Https.turn_on(params())
    wait_until(fn -> lego(fake) != [] end)
    started = System.monotonic_time(:millisecond)
    Https.turn_off()
    wait_until(fn -> calls(fake, "rm --force homeyard-caddy") != [] end)
    assert System.monotonic_time(:millisecond) - started < 2_500
    assert %{running: false, step: nil, error: nil} = Https.status()
    assert caddy(fake) == []
  end

  test "leaves Docker alone when HTTPS is off", %{fake: fake} do
    start_supervised!(Server)
    Https.status()
    refute File.exists?(Path.join(fake, "calls"))
  end

  test "checks what was filled in" do
    for {change, text} <- [
          {%{"name" => "host"}, "whole name"},
          {%{"name" => "../../etc.com"}, "whole name"},
          {%{"name" => "a.com {\n}"}, "whole name"},
          {%{"name" => "host.lan"}, "no public certificates for .lan"},
          {%{"name" => "192.168.1.20"}, "not an IP address"},
          {%{"variables" => %{}}, "API token"},
          {%{"provider" => "nope"}, "Choose where"},
          {%{"provider" => "other", "code" => "exec", "variables" => %{"other" => "A=b"}},
           "code"},
          {%{"provider" => "other", "code" => "--x", "variables" => %{"other" => "A=b"}}, "code"},
          {%{"provider" => "other", "code" => "vultr", "variables" => %{"other" => "a b"}},
           "NAME="}
        ] do
      assert {:error, message} = Https.turn_on(Map.merge(params(), change))
      assert message =~ text
    end
  end

  test "keeps the key when it isn't filled in again" do
    turn_on()
    assert :ok = Https.turn_on(params(""))
    assert Https.get().variables == %{"CF_DNS_API_TOKEN" => "right"}
    wait(& &1.running)
  end

  test "only allows pages of its own address" do
    Https.put(%Https{name: @name, provider: "cloudflare"})
    allowed? = &HomeyardWeb.Origin.allowed?(URI.parse(&1), ["localhost"])

    assert allowed?.("http://localhost:5000")
    assert allowed?.("https://homeyard.example.com")
    # An app on another port
    refute allowed?.("http://homeyard.example.com:8096")
    refute allowed?.("https://homeyard.example.com:8096")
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
