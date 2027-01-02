defmodule Homeyard.Https.Certificate do
  @moduledoc """
  Gets a certificate from Let's Encrypt, and renews it.

  This is done by [lego](https://go-acme.github.io/lego), in a container that only
  runs for a moment. It proves that the domain is the user's with a record in its
  DNS, so nothing has to be open to the internet.
  """

  alias Homeyard.Machine

  @image "goacme/lego:v5.10.3"
  @container "homeyard-certificate"
  # Those of a home network may remember that the record wasn't there, or have
  # other records for the domain
  @resolvers ["1.1.1.1:53", "8.8.8.8:53"]

  @type files :: %{cert: Path.t(), key: Path.t()}

  @doc """
  Gets the certificate for a name, unless there is one that doesn't need renewing.

  It is also for the names below it, so each app can have one.
  """
  @spec obtain(String.t(), String.t(), %{String.t() => String.t()}) ::
          :ok | {:error, String.t()}
  def obtain(name, provider, variables) do
    dir = dir(name)

    with :ok <- make_dir(dir),
         {:ok, real} <- real(dir),
         {:ok, %{uid: uid, gid: gid}} <- File.stat(dir) do
      # One that was still running when Homeyard stopped
      run(["rm", "--force", @container], [])

      # Without the values, as every user of the machine can see the arguments
      args =
        ["run", "--rm", "--name", @container, "--label", "homeyard.helper=true"] ++
          ["--user", "#{uid}:#{gid}", "--mount", "type=bind,source=#{real},target=/data"] ++
          Enum.flat_map(variables, fn {name, _value} -> ["--env", name] end) ++
          config(:docker_args, []) ++
          [config(:image, @image)] ++
          ["run", "--accept-tos", "--path", "/data", "--cert.name", "homeyard"] ++
          ["--domains", name, "--domains", "*." <> name, "--dns", provider] ++
          ["--log.format", "json", "--no-random-sleep"] ++
          config(:lego_args, Enum.flat_map(@resolvers, &["--dns.resolvers", &1]))

      case run(args, Map.to_list(variables)) do
        {_output, 0} -> if expires(name), do: :ok, else: {:error, "There is no certificate"}
        {output, _status} -> {:error, reason(output)}
      end
    else
      :error -> {:error, "Docker can't use the folder #{dir}"}
      {:error, reason} when is_atom(reason) -> {:error, "Homeyard can't write to #{dir}"}
    end
  end

  @doc """
  Stops getting a certificate. It does nothing when that isn't busy.
  """
  @spec cancel() :: :ok
  def cancel do
    run(["rm", "--force", @container], [])
    :ok
  end

  # The key is in there
  defp make_dir(dir) do
    with :ok <- File.mkdir_p(dir), do: File.chmod(dir, 0o700)
  end

  defp real(dir), do: Machine.real(dir)

  @spec files(String.t()) :: files()
  def files(name) do
    dir = Path.join(dir(name), "certificates")
    %{cert: Path.join(dir, "homeyard.crt"), key: Path.join(dir, "homeyard.key")}
  end

  @doc """
  When the certificate of a name is valid, or `nil` when there is none.
  """
  @spec expires(String.t()) :: %{from: DateTime.t(), until: DateTime.t()} | nil
  def expires(name) do
    with {:ok, pem} <- File.read(files(name).cert),
         [{:Certificate, der, _} | _] <- :public_key.pem_decode(pem) do
      certificate = :public_key.pkix_decode_cert(der, :otp)
      {:Validity, from, until} = certificate |> elem(1) |> elem(5)
      %{from: time(from), until: time(until)}
    else
      _ -> nil
    end
  end

  # UTCTime has two digits for the year, and is used until 2050
  defp time({:utcTime, text}), do: time({:generalTime, ~c"20" ++ text})

  defp time({:generalTime, text}) do
    <<year::binary-4, month::binary-2, day::binary-2, hour::binary-2, minute::binary-2,
      second::binary-2, "Z">> = to_string(text)

    {:ok, time, 0} =
      DateTime.from_iso8601("#{year}-#{month}-#{day}T#{hour}:#{minute}:#{second}Z")

    time
  end

  # Each has its own, as a certificate is only for the name it was made for. It was
  # checked that the name can't be another path.
  defp dir(name), do: Path.join(Application.fetch_env!(:homeyard, Homeyard.Https)[:dir], name)

  defp run(args, env) do
    System.cmd(config(:docker, "docker"), args, env: env, stderr_to_stdout: true)
  rescue
    error in ErlangError -> {"Docker can't be started: #{inspect(error.original)}", 1}
  end

  @doc """
  What went wrong, from what lego or Docker wrote.
  """
  @spec reason(String.t()) :: String.t()
  def reason(output) do
    lines = String.split(output, "\n", trim: true)

    error =
      Enum.find_value(Enum.reverse(lines), fn line ->
        case Jason.decode(line) do
          {:ok, %{"level" => "ERROR", "error" => error}} -> error
          _ -> nil
        end
      end) || List.last(lines) || "Docker didn't say why"

    # What comes before it is about how lego works
    error
    |> String.replace(~r/\A.*one or more domains had a problem: \[(.*)\]\z/s, "\\1")
    |> String.slice(0, 500)
  end

  defp config(key, default),
    do: :homeyard |> Application.get_env(Homeyard.Https, []) |> Keyword.get(key, default)
end
