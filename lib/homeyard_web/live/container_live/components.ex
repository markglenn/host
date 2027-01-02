defmodule HomeyardWeb.ContainerLive.Components do
  use Phoenix.Component

  import HomeyardWeb.CoreComponents, only: [button: 1, icon: 1]

  alias Homeyard.Containers.Container
  alias Homeyard.Containers.PortBinding
  alias Homeyard.Machine

  attr :container, Container, required: true

  def container_status(assigns) do
    assigns = assign(assigns, :state, Container.state(assigns.container))

    ~H"""
    <span class="inline-flex items-center gap-2 whitespace-nowrap">
      <span
        aria-hidden="true"
        class={[
          "box-border h-2.5 w-2.5 rounded-full border-2",
          @state == :running && "border-ok bg-ok",
          @state == :crashing && "border-warn bg-warn",
          @state == :busy && "animate-pulse border-ok",
          @state == :stopped && "border-soft"
        ]}
      />
      {status_label(@container)}
    </span>
    """
  end

  def status_label(container) do
    case Container.state(container) do
      :crashing -> "Crashing"
      :stopped when container.status == "exited" -> "Stopped"
      _ -> String.capitalize(container.status)
    end
  end

  @doc """
  Describes a problem from `Container.problem/1` as a title and an explanation.
  """
  def problem_text(container) do
    case Container.problem(container) do
      :crashing -> {"#{container.name} keeps restarting", exit_text(container)}
      :failed -> {"#{container.name} stopped with an error", exit_text(container)}
      :unhealthy -> {"#{container.name} is unhealthy", "Its health check is failing"}
      nil -> nil
    end
  end

  defp exit_text(container) do
    case Container.last_exit_code(container) do
      nil -> "Check the logs"
      code -> "Exited with code #{code}"
    end
  end

  @doc """
  The address of the container's web page, for a browser that opened Homeyard on this
  host. It is `nil` when there is none, or when `only_on_server?/2`.
  """
  def app_url(container, host) do
    if binding = running_web_port(container) do
      case PortBinding.reach(binding) do
        :everyone -> web_url(container, binding, host)
        :this_machine -> if this_machine?(host), do: web_url(container, binding, host)
        {:address, address} -> web_url(container, binding, address)
      end
    end
  end

  @doc """
  The address of the container's web page for Homeyard itself, which can also reach
  those that are only open on the server.
  """
  def server_url(container, host) do
    app_url(container, host) ||
      if binding = running_web_port(container), do: web_url(container, binding, "localhost")
  end

  @doc """
  Whether the container has a web page that only opens on the server itself, while
  Homeyard was opened on a host that other devices use.
  """
  def only_on_server?(container, host) do
    binding = running_web_port(container)
    binding != nil and PortBinding.reach(binding) == :this_machine and not this_machine?(host)
  end

  @doc """
  Whether a host in the address bar is that of the machine that the browser runs on.
  A tunnel also has such a host, and can't be told apart.
  """
  def this_machine?("127." <> _), do: true
  def this_machine?(host) when host in ["localhost", "::1"], do: true
  def this_machine?(_host), do: false

  defp running_web_port(container),
    do: if(Container.state(container) == :running, do: Container.web_port(container))

  defp web_url(container, binding, host) do
    https? =
      if Container.web_port_label(container),
        do: Container.https_label?(container),
        else: to_string(binding.container_port) in ["443", "8443"]

    URI.to_string(%URI{
      scheme: if(https?, do: "https", else: "http"),
      host: host,
      port: binding.host_port |> to_string() |> String.to_integer()
    })
  end

  def format_percent(nil), do: "–"
  def format_percent(percent), do: "#{:erlang.float_to_binary(percent / 1, decimals: 1)}%"

  @doc """
  Formats bytes with the units used for disks, where 1 GB is 1000 MB.
  """
  def format_bytes(nil), do: "–"

  def format_bytes(bytes) when bytes < 999_500_000, do: "#{round(bytes / 1_000_000)} MB"

  # Decimals stop being useful for larger sizes
  def format_bytes(bytes) when bytes < 99_950_000_000,
    do: "#{:erlang.float_to_binary(bytes / 1_000_000_000, decimals: 1)} GB"

  def format_bytes(bytes) when bytes < 999_500_000_000, do: "#{round(bytes / 1_000_000_000)} GB"

  def format_bytes(bytes),
    do: "#{:erlang.float_to_binary(bytes / 1_000_000_000_000, decimals: 1)} TB"

  def update_badge(assigns) do
    ~H"""
    <span class="inline-block whitespace-nowrap rounded-full bg-accent-light/20 px-2 py-0.5 text-[12px] font-medium">
      Update available
    </span>
    """
  end

  attr :container, Container, required: true

  @doc """
  Starts or stops one container.
  """
  def container_button(assigns) do
    action = if Container.state(assigns.container) == :stopped, do: "start", else: "stop"
    assigns = assign(assigns, :action, action)

    ~H"""
    <.start_stop
      action={@action}
      name={@container.name}
      phx-click={@action}
      phx-value-id={@container.id}
      disabled={
        Container.state(@container) == :busy or
          (@action == "stop" and Machine.own_container?(@container.id))
      }
    />
    """
  end

  attr :action, :string, required: true, values: ["start", "stop"]
  attr :name, :string, required: true, doc: "what it starts or stops"
  attr :label, :string, default: nil, doc: "instead of the action, while something is done"
  attr :rest, :global, include: ~w(disabled)

  def start_stop(assigns) do
    ~H"""
    <.button
      type="button"
      variant={if @action == "start", do: "primary", else: "secondary"}
      class="relative z-10 min-w-[92px] whitespace-nowrap text-sm"
      aria-label={
        if @label, do: "#{@name}: #{@label}", else: "#{String.capitalize(@action)} #{@name}"
      }
      {@rest}
    >
      <.icon
        :if={!@label}
        name={if @action == "start", do: "hero-play-mini", else: "hero-stop-mini"}
        class="-ml-1 mr-1 h-4 w-4"
      />
      {@label || String.capitalize(@action)}
    </.button>
    """
  end
end
