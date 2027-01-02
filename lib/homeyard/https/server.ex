defmodule Homeyard.Https.Server do
  @moduledoc """
  Keeps HTTPS working when the user turned it on: it has the certificate renewed, and
  looks whether Caddy runs.

  Docker commands can take a while, as the first ones download lego and Caddy. They
  run one after the other in a task, and what the user changes in the meantime comes
  next.
  """
  use GenServer

  require Logger

  alias Homeyard.Https
  alias Homeyard.Https.Caddy
  alias Homeyard.Https.Certificate
  alias Homeyard.Https.Network

  @look_after :timer.minutes(1)
  # While Caddy starts, and when something is wrong
  @look_soon :timer.seconds(2)
  @look_again :timer.seconds(15)
  # Let's Encrypt only allows a few failures in an hour
  @renew_after :timer.hours(12)

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    state = %{
      https: Https.get(),
      task: nil,
      timer: nil,
      # What to do next: nothing, :look, :certificate or :remove
      next: nil,
      # Why there is no new certificate, and when one was last asked for
      certificate_error: nil,
      asked: nil,
      step: nil,
      running: false,
      error: nil
    }

    {:ok, state, {:continue, :look}}
  end

  @impl true
  def handle_continue(:look, %{https: nil} = state), do: {:noreply, state}
  def handle_continue(:look, state), do: {:noreply, next(state, :look)}

  @impl true
  def handle_call(:status, _from, state),
    do: {:reply, Map.take(state, [:step, :running, :error]), state}

  def handle_call({:turn_on, https}, _from, state) do
    Https.put(https)
    {:reply, :ok, start_over(%{state | https: https})}
  end

  def handle_call(:retry, _from, %{https: nil} = state), do: {:reply, :ok, state}
  def handle_call(:retry, _from, state), do: {:reply, :ok, start_over(state)}

  def handle_call(:turn_off, _from, state) do
    Https.put(nil)

    state =
      change(%{state | https: nil, certificate_error: nil}, %{
        step: nil,
        running: false,
        error: nil
      })

    {:reply, :ok, next(state, :remove)}
  end

  @impl true
  def handle_info(:look, %{https: nil} = state), do: {:noreply, next(state, :remove)}
  def handle_info(:look, state), do: {:noreply, next(state, :look)}

  def handle_info({ref, result}, %{task: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, done(%{state | task: nil}, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{task: %{ref: ref}} = state),
    do:
      {:noreply, done(%{state | task: nil}, {:error, "Something went wrong. The log says what"})}

  def handle_info(_message, state), do: {:noreply, state}

  defp start_over(state) do
    %{state | certificate_error: nil}
    |> change(%{step: :certificate, running: false, error: nil})
    |> next(:certificate)
  end

  # A look must not replace what the user asked for
  defp next(%{task: task} = state, :look) when task != nil,
    do: %{state | next: state.next || :look}

  # Getting a certificate can take minutes, and isn't of use anymore
  defp next(%{task: task} = state, action) when task != nil do
    Task.Supervisor.start_child(Https.TaskSupervisor, &Certificate.cancel/0)
    %{state | next: action}
  end

  defp next(state, action) do
    if state.timer, do: Process.cancel_timer(state.timer)
    https = state.https
    ask? = action == :certificate or (action == :look and renew?(state))

    task =
      Task.Supervisor.async_nolink(Https.TaskSupervisor, fn ->
        if action == :remove, do: Caddy.remove(), else: work(https, ask?)
      end)

    %{state | task: task, timer: nil, next: nil, asked: if(ask?, do: now(), else: state.asked)}
  end

  defp work(%{name: name} = https, ask?) do
    # lego leaves one alone that is valid for long enough
    certificate =
      if ask?, do: Certificate.obtain(name, https.provider, https.variables), else: :same

    {certificate, if(Certificate.expires(name), do: Caddy.ensure(name)), Network.problem(name)}
  end

  # The first certificate is only asked for by the user, who may have to change
  # something first
  defp renew?(%{https: https, asked: asked}) do
    with %{from: from, until: until} <- Certificate.expires(https.name) do
      left = DateTime.diff(until, DateTime.utc_now())

      left < DateTime.diff(until, from) / 2 and
        (asked == nil or now() - asked > @renew_after)
    else
      nil -> false
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  # The result is about what the user has changed since
  defp done(%{next: action} = state, _result) when action in [:certificate, :remove],
    do: next(state, action)

  defp done(%{https: nil} = state, :ok), do: %{state | next: nil}

  # Homeyard would stay open there, so this is tried until it works
  defp done(%{https: nil} = state, {:error, message}) do
    Logger.error("Could not remove Caddy: #{message}")
    look_after(state, @look_again)
  end

  defp done(state, {:error, message}), do: failed(state, message)

  defp done(state, {certificate, caddy, problem}) do
    state = certificate(state, certificate)

    case caddy do
      :running ->
        error = state.certificate_error || problem
        state |> change(%{step: nil, running: true, error: error}) |> look_after(@look_after)

      :starting ->
        state |> change(%{step: :starting, running: false, error: nil}) |> look_after(@look_soon)

      {:error, message} ->
        failed(state, message)

      nil ->
        failed(state, state.certificate_error || "There is no certificate yet")
    end
  end

  defp certificate(state, :same), do: state
  defp certificate(state, :ok), do: %{state | certificate_error: nil}

  defp certificate(state, {:error, message}) do
    Logger.error("No certificate for #{state.https.name}: #{message}")
    %{state | certificate_error: message}
  end

  defp failed(state, message) do
    if message != state.error,
      do: Logger.error("HTTPS for #{state.https.name} failed: #{message}")

    state |> change(%{step: nil, running: false, error: message}) |> look_after(@look_again)
  end

  defp look_after(state, time),
    do: %{state | next: nil, timer: Process.send_after(self(), :look, time)}

  defp change(state, new) do
    if Map.take(state, Map.keys(new)) != new, do: Https.broadcast()
    Map.merge(state, new)
  end
end
