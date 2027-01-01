defmodule Host.Https.Server do
  @moduledoc """
  Listens for HTTPS when the user turned it on, and keeps the certificate valid.

  It only listens on the address that the name leads to, and looks now and then
  whether that is still the same, as a router can give this machine another one.
  """
  use GenServer

  require Logger

  alias Host.Https
  alias Host.Https.Certificate
  alias Host.Https.Network

  @look_after :timer.minutes(1)
  # Let's Encrypt only allows a few failures in an hour
  @renew_after :timer.hours(12)

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    # When the listener can't start, that is an answer and not a reason to stop
    Process.flag(:trap_exit, true)

    state = %{
      https: Https.get(),
      listener: nil,
      # Where that listens, and with which certificate
      at: nil,
      task: nil,
      step: nil,
      error: nil,
      renewed: nil
    }

    {:ok, state, {:continue, :look}}
  end

  @impl true
  def handle_continue(:look, state) do
    Process.send_after(self(), :look, @look_after)
    {:noreply, state |> listen() |> renew()}
  end

  @impl true
  def handle_call(:status, _from, state),
    do: {:reply, %{step: state.step, running: state.listener != nil, error: state.error}, state}

  def handle_call({:turn_on, _https}, _from, %{task: task} = state) when task != nil,
    do: {:reply, {:error, "Host is still busy with the last change"}, state}

  def handle_call({:turn_on, https}, _from, state) do
    Https.put(https)
    {:reply, :ok, %{state | https: https} |> stop_listening() |> set_up()}
  end

  def handle_call(:retry, _from, %{https: https, task: nil} = state) when https != nil,
    do: {:reply, :ok, set_up(state)}

  def handle_call(:retry, _from, state), do: {:reply, :ok, state}

  def handle_call(:turn_off, _from, state) do
    if state.task, do: Task.Supervisor.terminate_child(Https.TaskSupervisor, state.task.pid)
    if state.task, do: Process.demonitor(state.task.ref, [:flush])
    Https.put(nil)
    state = %{stop_listening(state) | https: nil, task: nil, step: nil, error: nil}
    Https.broadcast()
    {:reply, :ok, state}
  end

  @impl true
  def handle_info(:look, state), do: handle_continue(:look, state)

  # The name leads to this machine, so a certificate is of use
  def handle_info({ref, {:found, ip}}, %{task: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    https = %{state.https | ip: Network.format(ip)}
    Https.put(https)
    {:noreply, get_certificate(%{state | https: https, step: :certificate})}
  end

  def handle_info({ref, result}, %{task: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(state, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{task: %{ref: ref}} = state),
    do: {:noreply, finish(state, {:error, "Something went wrong. The log says what"})}

  def handle_info({:EXIT, pid, reason}, %{listener: pid} = state) do
    Logger.error("The HTTPS listener stopped: #{inspect(reason)}")
    {:noreply, %{state | listener: nil, at: nil}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp finish(state, result) do
    state = %{state | task: nil, step: nil, renewed: now()}

    state =
      case result do
        :ok ->
          listen(%{state | error: nil})

        {:error, message} ->
          Logger.error("HTTPS for #{state.https.name} failed: #{message}")
          %{state | error: message}
      end

    Https.broadcast()
    state
  end

  defp set_up(%{https: %{name: name}} = state) do
    state = %{state | step: :checking, error: nil}

    start(state, fn ->
      with {:ok, ip} <- Network.find(name), do: {:found, ip}
    end)
  end

  defp get_certificate(%{https: https} = state),
    do: start(state, fn -> Certificate.obtain(https.name, https.provider, https.variables) end)

  defp start(state, fun) do
    task = Task.Supervisor.async_nolink(Https.TaskSupervisor, fun)
    state = %{state | task: task}
    Https.broadcast()
    state
  end

  # lego leaves one alone that is valid for long enough. The first certificate is
  # only asked for by the user, who may have to change something first.
  defp renew(%{https: https, task: nil} = state) when https != nil do
    with %{from: from, until: until} <- Certificate.expires(https.name),
         left = DateTime.diff(until, DateTime.utc_now()),
         true <- left < DateTime.diff(until, from) / 2,
         true <- state.renewed == nil or now() - state.renewed > @renew_after do
      get_certificate(%{state | renewed: now()})
    else
      _ -> state
    end
  end

  defp renew(state), do: state

  defp now, do: System.monotonic_time(:millisecond)

  # Starts, moves or restarts the listener when something is different
  defp listen(%{https: nil} = state), do: state
  defp listen(%{task: task} = state) when task != nil, do: state

  defp listen(%{https: https} = state) do
    with %{until: until} <- Certificate.expires(https.name),
         {:ok, ip} <- address(https) do
      at = {ip, https.port, until}

      if at == state.at do
        state
      else
        https = %{https | ip: Network.format(ip)}
        Https.put(https)
        start_listening(%{stop_listening(state) | https: https}, at)
      end
    else
      nil -> state
      {:error, message} -> changed(state, %{stop_listening(state) | error: message})
    end
  end

  # Without internet, the name can't be looked up. The address is still good then.
  defp address(%{name: name, ip: last}) do
    with {:error, message} <- Network.find(name),
         {:error, _} <- last_address(name, last),
         do: {:error, message}
  end

  defp last_address(_name, nil), do: {:error, :none}

  defp last_address(name, last) do
    {:ok, ip} = last |> to_charlist() |> :inet.parse_ipv4strict_address()

    if Network.usable?(ip) and Network.lookup(name) == [],
      do: {:ok, ip},
      else: {:error, :gone}
  end

  defp start_listening(%{https: https} = state, {ip, port, _until} = at) do
    files = Certificate.files(https.name)

    options = [
      ip: ip,
      port: port,
      certfile: files.cert,
      keyfile: files.key,
      cipher_suite: :strong,
      startup_log: false,
      thousand_island_options: [shutdown_timeout: 500]
    ]

    # The same one as for the address without HTTPS
    [%{start: {module, function, args}}] =
      Bandit.PhoenixAdapter.child_specs(HostWeb.Endpoint,
        otp_app: :host,
        code_reloader: HostWeb.Endpoint.config(:code_reloader),
        https: options
      )

    case apply(module, function, args) do
      {:ok, pid} ->
        Logger.info("Host is also at #{Https.url(https)}")
        changed(state, %{state | listener: pid, at: at, error: nil})

      {:error, reason} ->
        changed(state, %{state | error: listen_error(reason, port)})
    end
  end

  defp changed(state, new) do
    if {state.listener, state.error} != {new.listener, new.error}, do: Https.broadcast()
    new
  end

  defp listen_error(reason, port) do
    reason = inspect(reason)

    cond do
      reason =~ "eaddrinuse" ->
        "Another program already uses port #{port}. Choose another one, such as 5443"

      reason =~ "eacces" ->
        "Host isn't allowed to use port #{port}. Choose one above 1023, such as 5443"

      true ->
        Logger.error("Can't listen for HTTPS: #{reason}")
        "Host can't use port #{port}. The log says why"
    end
  end

  defp stop_listening(%{listener: nil} = state), do: %{state | at: nil}

  defp stop_listening(%{listener: pid} = state) do
    Process.unlink(pid)
    ref = Process.monitor(pid)
    Process.exit(pid, :shutdown)

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    after
      5_000 -> Process.exit(pid, :kill)
    end

    %{state | listener: nil, at: nil}
  end
end
