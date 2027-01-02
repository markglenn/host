defmodule Homeyard.Https.Caddy do
  @moduledoc """
  Runs [Caddy](https://caddyserver.com) in a container, in front of Homeyard.

  `Homeyard.Https.Certificate` has its certificate. Caddy only reads that when it starts,
  so its container is replaced for a new one, as for every other change.

  It is on the network of the machine. That way it reaches Homeyard on 127.0.0.1, and
  sees the real address of visitors, which decides who may open Homeyard.
  """

  alias Homeyard.Https.Certificate
  alias Homeyard.Https.Network
  alias Homeyard.Machine

  @image "caddy:2.11.9"
  @container "homeyard-caddy"
  @label "homeyard.config"

  @doc """
  Makes sure that Caddy runs for a name that has a certificate.

  It is `:starting` when something was done for that, and has to be looked at again.
  """
  @spec ensure(String.t()) :: :running | :starting | {:error, String.t()}
  def ensure(name) do
    dir = Path.join(Application.fetch_env!(:homeyard, Homeyard.Https)[:dir], "caddy")
    certificates = Path.dirname(Certificate.files(name).cert)
    text = caddyfile(name, Network.tailscale())

    with :ok <- write(dir, text),
         {:ok, real} <- Machine.real(dir),
         {:ok, real_certificates} <- Machine.real(certificates),
         {:ok, %{uid: uid, gid: gid}} <- File.stat(dir),
         args = args(real, real_certificates, "#{uid}:#{gid}"),
         hash = hash([args, text, Certificate.expires(name)]),
         {:ok, container} <- inspect_container() do
      cond do
        container == nil or container.hash != hash ->
          with :ok <- check_docker(),
               :ok <- remove(),
               :ok <- docker(["run", "--detach", "--label", "#{@label}=#{hash}"] ++ args),
               do: :starting

        container.status in ["exited", "created"] ->
          with :ok <- docker(["start", @container]), do: :starting

        container.status == "running" ->
          :running

        true ->
          if error = last_error(container), do: {:error, error}, else: :starting
      end
    else
      :error -> {:error, "Docker can't use the folder #{dir}"}
      {:error, reason} when is_atom(reason) -> {:error, "Homeyard can't write to #{dir}"}
      {:error, message} -> {:error, message}
    end
  end

  @spec remove() :: :ok | {:error, String.t()}
  def remove, do: docker(["rm", "--force", @container])

  # It runs as the user of Homeyard, with no other right than to use ports 80 and 443
  defp args(dir, certificates, user) do
    ["--name", @container, "--label", "homeyard.helper=true", "--label", "homeyard.name=Caddy"] ++
      ["--restart", "unless-stopped", "--network", "host", "--user", user] ++
      ["--cap-drop", "ALL", "--cap-add", "NET_BIND_SERVICE", "--read-only"] ++
      ["--log-driver", "local", "--mount", "type=bind,source=#{dir},target=/data"] ++
      ["--mount", "type=bind,source=#{certificates},target=/certificates,readonly", @image] ++
      ["caddy", "run", "--config", "/data/Caddyfile", "--adapter", "caddyfile"]
  end

  @doc """
  The configuration of Caddy for a name, and the address of this machine in Tailscale.

  Homeyard controls the machine, so only visitors with a private address get to it, also
  with the password. Those of
  Tailscale have one that an internet provider can also use for its customers, so they
  only count when they come in through Tailscale.
  """
  @spec caddyfile(String.t(), Network.ip() | nil) :: String.t()
  def caddyfile(name, tailscale) do
    """
    {
    \tadmin off
    \tpersist_config off
    \tauto_https disable_certs
    \tservers {
    \t\tprotocols h1 h2
    \t}
    }

    #{name} {
    \ttls /certificates/homeyard.crt /certificates/homeyard.key
    \t@home remote_ip private_ranges
    #{tailscale && tailscale_matcher(tailscale)}\troute {
    \t\treverse_proxy @home #{upstream()}
    #{tailscale && "\t\treverse_proxy @tailscale #{upstream()}\n"}\t\trespond "Homeyard only opens from your home network." 403
    \t}
    }
    """
  end

  defp tailscale_matcher(ip) do
    """
    \t@tailscale {
    \t\tremote_ip 100.64.0.0/10
    \t\tvars {http.request.local.host} #{Network.format(ip)}
    \t}
    """
  end

  # Where Homeyard listens itself
  defp upstream do
    http = HomeyardWeb.Endpoint.config(:http) || []

    ip =
      case http[:ip] do
        ip when ip in [nil, {0, 0, 0, 0}] -> "127.0.0.1"
        {0, 0, 0, 0, 0, 0, 0, 0} -> "[::1]"
        ip when tuple_size(ip) == 8 -> "[#{:inet.ntoa(ip)}]"
        ip -> to_string(:inet.ntoa(ip))
      end

    "#{ip}:#{http[:port]}"
  end

  defp write(dir, text) do
    path = Path.join(dir, "Caddyfile")

    with :ok <- File.mkdir_p(dir),
         :ok <- File.chmod(dir, 0o700) do
      if File.read(path) == {:ok, text}, do: :ok, else: File.write(path, text)
    end
  end

  defp hash(term),
    do: :crypto.hash(:sha256, :erlang.term_to_binary(term)) |> Base.encode16(case: :lower)

  defp inspect_container do
    format = ~s({{.State.Status}} {{.State.StartedAt}} {{index .Config.Labels "#{@label}"}})

    case run(["container", "inspect", "--format", format, @container]) do
      {output, 0} ->
        [status, started | hash] = String.split(output)
        {:ok, %{status: status, started: started, hash: List.first(hash)}}

      {output, _status} ->
        if output =~ ~r/no such/i, do: {:ok, nil}, else: {:error, docker_error(output)}
    end
  end

  # In these, every visitor seems to come from a private address, so the rule that
  # keeps others out of Homeyard would let everyone in
  defp check_docker do
    case run(["info", "--format", "{{.OperatingSystem}} {{json .SecurityOptions}}"]) do
      {output, 0} ->
        if output =~ ~r/docker desktop|name=rootless/i,
          do:
            {:error,
             "This doesn't work with Docker Desktop or rootless Docker, as Homeyard then can't " <>
               "tell visitors from the internet and from your home apart"},
          else: :ok

      {output, _status} ->
        {:error, docker_error(output)}
    end
  end

  # Errors of an earlier start may be solved
  defp last_error(%{started: started}) do
    {output, _status} = run(["logs", "--since", started, "--tail", "200", @container])
    reason(output)
  end

  @doc """
  Why Caddy doesn't start, from its log.
  """
  @spec reason(String.t()) :: String.t() | nil
  def reason(log) do
    log
    |> String.split("\n", trim: true)
    |> Enum.reverse()
    |> Enum.find_value(fn line ->
      case Jason.decode(line) do
        {:ok, %{"level" => "error", "msg" => "loading initial config: " <> error}} ->
          start_error(error)

        _ ->
          nil
      end
    end)
    |> then(&(&1 && String.slice(&1, 0, 500)))
  end

  defp start_error(error) do
    case Regex.run(~r/:(\d+): bind: address already in use/, error) do
      [_, port] -> "Another program already uses port #{port}. Caddy needs both 80 and 443"
      nil -> "Caddy can't start: #{error}"
    end
  end

  defp docker(args) do
    case run(args) do
      {_output, 0} -> :ok
      {output, _status} -> {:error, docker_error(output)}
    end
  end

  # The progress of a download comes before it, and a tip can come after it
  defp docker_error(output) do
    lines = String.split(output, "\n", trim: true)
    error = Enum.find(lines, &(&1 =~ ~r/error|denied|cannot/i)) || List.last(lines)
    String.slice(error || "Docker didn't say why", 0, 500)
  end

  defp run(args) do
    docker = Application.get_env(:homeyard, Homeyard.Https, [])[:docker] || "docker"
    System.cmd(docker, args, stderr_to_stdout: true)
  rescue
    error in ErlangError -> {"Docker can't be started: #{inspect(error.original)}", 1}
  end
end
