defmodule HostWeb.HomeLive do
  use HostWeb, :live_view

  import HostWeb.AppIcon
  import HostWeb.ContainerLive.Components

  alias Host.Containers
  alias Host.Containers.Container
  alias Host.Clock
  alias Host.Metrics
  alias HostWeb.ContainerLive.Actions

  @refresh_after :timer.seconds(3)

  # The number of measurements in the graphs
  @history 40

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Actions.subscribe()
      Process.send_after(self(), :refresh, 500)
    end

    {:ok,
     socket
     |> assign(
       active_tab: :home,
       clock: Clock.format(),
       page_title: "Home",
       notice_id: nil,
       cpu_history: [],
       memory_history: [],
       metrics: Metrics.sample()
     )
     |> Actions.load()}
  end

  @impl true
  def handle_params(_params, uri, socket),
    do: {:noreply, assign(socket, :host, URI.parse(uri).host)}

  @impl true
  def handle_event("notice", %{"id" => id}, socket),
    do: {:noreply, assign(socket, :notice_id, id)}

  def handle_event("close-notice", _params, socket),
    do: {:noreply, assign(socket, :notice_id, nil)}

  def handle_event("start", %{"id" => id}, socket) do
    :ok = Actions.run("start", id)
    {:noreply, socket}
  end

  @impl true
  def handle_info(:refresh, socket) do
    {:noreply,
     start_async(socket, :refresh, fn -> {Metrics.sample(), Containers.fetch_containers()} end)}
  end

  def handle_info(:containers_refresh, socket), do: {:noreply, Actions.load(socket)}

  def handle_info({:container_status_update, {id, status}}, socket),
    do: {:noreply, Actions.put_status(socket, id, status)}

  @impl true
  def handle_async(:refresh, result, socket) do
    Process.send_after(self(), :refresh, @refresh_after)

    case result do
      {:ok, {metrics, containers}} ->
        {:noreply, socket |> put_metrics(metrics) |> Actions.put_fetched(containers)}

      {:exit, _reason} ->
        {:noreply, socket}
    end
  end

  defp put_metrics(socket, metrics) do
    cpu = Metrics.cpu_percent(socket.assigns.metrics.cpu_times, metrics.cpu_times)
    memory = metrics.memory && 100 * metrics.memory.used / metrics.memory.total

    socket
    |> assign(:metrics, metrics)
    |> update(:cpu_history, &add_history(&1, cpu))
    |> update(:memory_history, &add_history(&1, memory))
  end

  defp add_history(history, nil), do: history
  defp add_history(history, value), do: Enum.take(history ++ [value], -@history)

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        notice: Enum.find(assigns.containers, &(&1.id == assigns.notice_id)),
        problems: Enum.filter(assigns.containers, &Container.problem/1)
      )

    ~H"""
    <main class="flex w-full max-w-[1180px] flex-wrap items-start gap-x-[72px] gap-y-12 pt-6 text-base">
      <div class="flex min-w-0 flex-[999_1_480px] flex-col gap-12">
        <.clock format={@clock} />
        <p :if={@docker_error} role="alert" class="glass px-6 py-5">
          Can't reach Docker. Check that it is running and that Host may use its socket.
        </p>
        <p :if={@containers == [] and not @docker_error} class="glass px-6 py-5">
          No apps yet. Install one from the <.link
            navigate={~p"/store"}
            class="font-semibold underline"
          >store</.link>.
        </p>
        <div class="grid grid-cols-[repeat(auto-fit,minmax(min(150px,40%),1fr))] gap-x-5 gap-y-8 [text-shadow:0_1px_8px_rgb(var(--backdrop)/.65)]">
          <.app
            :for={container <- @containers}
            :if={not Container.helper?(container)}
            container={container}
            host={@host}
          />
        </div>
      </div>

      <div class="flex min-w-0 flex-[1_1_340px] flex-col gap-[18px]">
        <.storage :if={@metrics.storage} storage={@metrics.storage} />

        <div class="grid grid-cols-2 gap-[18px]">
          <.graph
            :if={@metrics.cpu_times}
            title="CPU"
            value={if cpu = List.last(@cpu_history), do: "#{round(cpu)}%", else: "–"}
            history={@cpu_history}
            max={max(Enum.max(@cpu_history, fn -> 0 end) * 1.2, 20)}
            class="text-graph-1"
          />
          <.graph
            :if={@metrics.memory}
            title="Memory"
            value={format_bytes(@metrics.memory.used)}
            history={@memory_history}
            max={100}
            class="text-graph-2"
          />
        </div>

        <section class="glass px-6 pb-3 pt-[22px]">
          <h2 class="mb-1.5 text-[15px] font-medium text-label">Needs attention</h2>
          <p :if={@problems == []} class="pb-2.5">Nothing right now</p>
          <div class="divide-y divide-ink/20">
            <.link
              :for={container <- @problems}
              navigate={~p"/containers/#{container.id}"}
              class="flex min-h-[60px] items-center justify-between gap-3 py-2"
            >
              <% {title, text} = problem_text(container) %>
              <span class="min-w-0">
                <span class="block font-semibold [overflow-wrap:anywhere]">{title}</span>
                <span class="block text-sm text-label">{text}</span>
              </span>
              <.icon name="hero-chevron-right-mini" class="flex-none" />
            </.link>
          </div>
        </section>
      </div>
    </main>
    <div
      role="status"
      class="pointer-events-none fixed inset-x-0 bottom-32 z-20 flex justify-center px-4"
    >
      <.notice :if={@notice} container={@notice} host={@host} />
    </div>
    """
  end

  attr :format, :string, required: true

  defp clock(assigns) do
    assigns = assign(assigns, :now, NaiveDateTime.local_now())

    ~H"""
    <div id="clock" phx-hook="ClockHook" phx-update="ignore" data-format={@format}>
      <h1 data-clock="greeting" class="text-[26px] font-medium leading-[1.4]">Welcome</h1>
      <div
        data-clock="time"
        class="text-[80px] font-light leading-[1.05] tracking-[-0.03em] tabular-nums sm:text-[104px]"
      >
        {Calendar.strftime(@now, if(@format == "24", do: "%H:%M", else: "%-I:%M"))}
      </div>
      <div data-clock="date" class="mt-1 text-lg text-label">
        {Calendar.strftime(@now, "%A, %B %-d")}
      </div>
    </div>
    """
  end

  attr :container, Container, required: true
  attr :host, :string, required: true

  defp app(assigns) do
    assigns =
      assign(assigns,
        url: app_url(assigns.container, assigns.host),
        state: Container.state(assigns.container)
      )

    ~H"""
    <a
      :if={@url}
      id={"app-#{@container.id}"}
      href={@url}
      target="_blank"
      rel="noopener"
      class="app flex flex-col items-center gap-3"
    >
      <.app_label container={@container} state={@state} />
    </a>
    <button
      :if={!@url}
      id={"app-#{@container.id}"}
      type="button"
      phx-click="notice"
      phx-value-id={@container.id}
      class="app flex flex-col items-center gap-3"
    >
      <.app_label container={@container} state={@state} />
    </button>
    """
  end

  defp app_label(assigns) do
    ~H"""
    <.app_icon
      name={@container.name}
      image={@container.image}
      logo={Container.logo(@container)}
      dimmed={@state in [:stopped, :busy]}
      alert={Container.problem(@container) != nil}
    />
    <span class="max-w-full text-center font-medium [overflow-wrap:anywhere]">
      {@container.name}
      <span :if={@state in [:stopped, :busy]}>({String.downcase(status_label(@container))})</span>
    </span>
    """
  end

  attr :container, Container, required: true
  attr :host, :string, required: true

  defp notice(assigns) do
    assigns =
      assign(assigns,
        state: Container.state(assigns.container),
        url: app_url(assigns.container, assigns.host)
      )

    ~H"""
    <div class="toast pointer-events-auto flex min-h-[56px] flex-wrap items-center gap-x-3 gap-y-2 py-1.5 pl-6 pr-2 text-base">
      <span class="pr-2 font-medium [overflow-wrap:anywhere]">
        {notice_text(@container, @state, @url)}
      </span>
      <button
        :if={@state == :stopped}
        type="button"
        phx-click="start"
        phx-value-id={@container.id}
        class={notice_action()}
      >
        Start
      </button>
      <a :if={@url} href={@url} target="_blank" rel="noopener" class={notice_action()}>Open</a>
      <.link
        :if={@state in [:running, :crashing] and is_nil(@url)}
        navigate={~p"/containers/#{@container.id}"}
        class={notice_action()}
      >
        See logs
      </.link>
      <button
        type="button"
        phx-click="close-notice"
        aria-label="Close"
        class="flex h-11 w-11 items-center justify-center rounded-full hover:bg-dialog/10"
      >
        <.icon name="hero-x-mark-mini" />
      </button>
    </div>
    """
  end

  defp notice_action,
    do:
      "inline-flex min-h-[44px] items-center rounded-full bg-accent px-[22px] font-semibold text-on-accent hover:bg-accent-dark"

  defp notice_text(container, :crashing, _url), do: "#{container.name} keeps restarting"
  defp notice_text(container, :running, nil), do: "#{container.name} has no web page to open"

  defp notice_text(container, _state, _url),
    do: "#{container.name} is #{String.downcase(status_label(container))}"

  attr :storage, :map, required: true

  defp storage(assigns) do
    ~H"""
    <section class="glass px-6 py-[22px]">
      <h2 class="text-[15px] font-medium text-label">Storage</h2>
      <div class="mt-0.5 text-[32px] font-medium leading-[1.4] tracking-[-0.01em]">
        {format_bytes(@storage.free)} free
      </div>
      <div class="my-3.5 h-3 overflow-hidden rounded-md bg-ink/20">
        <div
          class="h-full bg-graph-2"
          style={"width: #{Float.round(100 * @storage.used / @storage.total, 1)}%"}
        />
      </div>
      <div class="flex flex-wrap gap-x-[18px] gap-y-1 text-sm">
        <span class="inline-flex items-center gap-[7px]">
          <span aria-hidden="true" class="h-[9px] w-[9px] rounded-full bg-graph-2" />
          Used {format_bytes(@storage.used)}
        </span>
        <span class="inline-flex items-center gap-[7px]">
          <span aria-hidden="true" class="h-[9px] w-[9px] rounded-full bg-ink/40" />
          Total {format_bytes(@storage.total)}
        </span>
      </div>
    </section>
    """
  end

  attr :title, :string, required: true
  attr :value, :string, required: true
  attr :history, :list, required: true
  attr :max, :any, required: true
  attr :class, :string, required: true, doc: "the text color, which the graph is drawn in"

  defp graph(assigns) do
    assigns = assign(assigns, :line, line(assigns.history, assigns.max))

    ~H"""
    <section class="glass overflow-hidden">
      <div class="px-[22px] pt-5">
        <h2 class="text-[15px] font-medium text-label">{@title}</h2>
        <div class="mt-0.5 whitespace-nowrap text-[32px] font-medium leading-[1.4]">{@value}</div>
      </div>
      <svg
        aria-hidden="true"
        width="100%"
        height="58"
        viewBox="0 0 160 58"
        preserveAspectRatio="none"
        class={["block", @class]}
      >
        <g :if={@line}>
          <path d={"#{@line}V58H0z"} fill="currentColor" fill-opacity=".27" />
          <path
            d={@line}
            fill="none"
            stroke="currentColor"
            stroke-width="2.5"
            vector-effect="non-scaling-stroke"
          />
        </g>
      </svg>
    </section>
    """
  end

  # A smooth line through the measurements, on a canvas of 160 by 58
  defp line([], _max), do: nil
  defp line([value], max), do: line([value, value], max)

  defp line(history, max) do
    step = 160 / (length(history) - 1)
    [first | points] = Enum.map(history, &Float.round(54 - 48 * min(&1 / max, 1), 1))

    {path, _} =
      points
      |> Enum.with_index(1)
      |> Enum.map_reduce(first, fn {y, index}, previous ->
        x = Float.round(index * step, 1)
        middle = Float.round((index - 0.5) * step, 1)
        {"C#{middle} #{previous} #{middle} #{y} #{x} #{y}", y}
      end)

    "M0 #{first}#{path}"
  end
end
