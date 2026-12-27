defmodule HostWeb.ContainerLive.Index do
  use HostWeb, :live_view

  import HostWeb.AppIcon
  import HostWeb.ContainerLive.Components

  alias Host.Apps
  alias Host.Containers
  alias Host.Containers.Container
  alias Host.Machine
  alias HostWeb.ContainerLive.Actions

  @refresh_after :timer.seconds(4)

  @filters [{"all", "All"}, {"running", "Running"}, {"stopped", "Not running"}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Actions.subscribe()

    {:ok,
     socket
     |> assign(
       active_tab: :manage,
       page_title: "Manage",
       filter: "all",
       pane: "logs",
       stats: %{},
       selected_id: nil,
       selected: nil,
       configure: nil,
       log_topic: nil,
       timer: nil
     )
     |> Actions.load()
     |> refresh()}
  end

  @impl true
  def handle_params(params, uri, socket) do
    {:noreply,
     socket
     |> assign(host: URI.parse(uri).host, selected_id: params["id"])
     |> select()}
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket),
    do: {:noreply, assign(socket, :filter, filter)}

  def handle_event("pane", %{"pane" => pane}, socket),
    do: {:noreply, assign(socket, :pane, pane)}

  def handle_event(action, %{"id" => id}, socket) when action in ["start", "stop", "restart"] do
    :ok = Actions.run(action, id)
    {:noreply, socket}
  end

  @impl true
  # Docker was reconnected, so status updates may have been missed
  def handle_info(:containers_refresh, socket),
    do: {:noreply, socket |> Actions.load() |> select()}

  def handle_info({:container_status_update, {id, status}}, socket),
    do: {:noreply, socket |> Actions.put_status(id, status) |> select() |> refresh()}

  def handle_info(:refresh, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_async(:refresh, {:ok, {stats, result}}, socket) do
    {:noreply,
     socket
     |> assign(:stats, stats)
     |> Actions.put_fetched(result)
     |> select()
     |> schedule_refresh()}
  end

  def handle_async(:refresh, {:exit, _reason}, socket), do: {:noreply, schedule_refresh(socket)}

  # A newer refresh replaces one that is still running
  defp refresh(socket) do
    if connected?(socket) do
      containers = socket.assigns.containers

      socket
      |> cancel_timer()
      |> start_async(:refresh, fn ->
        # The stats are slow, so get the status after them to have it up to date
        stats = Containers.list_stats(containers)
        {stats, Containers.fetch_containers()}
      end)
    else
      socket
    end
  end

  defp schedule_refresh(socket) do
    socket = cancel_timer(socket)
    assign(socket, :timer, Process.send_after(self(), :refresh, @refresh_after))
  end

  defp cancel_timer(socket) do
    if socket.assigns.timer, do: Process.cancel_timer(socket.assigns.timer)
    assign(socket, :timer, nil)
  end

  # Without a container in the URL, or when it was removed, the first is shown
  defp select(socket) do
    %{containers: containers, selected_id: id, selected: previous} = socket.assigns
    selected = Enum.find(containers, List.first(containers), &(&1.id == id))

    # The logs end when the container stops, so read them again once it started
    new_logs? =
      selected &&
        (is_nil(previous) or previous.id != selected.id or
           (selected.status == "running" and previous.status != "running"))

    socket = assign(socket, selected: selected, configure: selected && configure(selected))
    if new_logs?, do: assign(socket, :log_topic, Ecto.UUID.generate()), else: socket
  end

  # Where the settings of a container can be changed, which depends on who has them.
  # Docker can't change its ports, so it has to be created again for that.
  defp configure(container) do
    app = Apps.find_by_container(container)

    cond do
      Machine.own_container?(container.id) ->
        {:note, "Host can't change its own port. Change it where you started Host."}

      app && app.source == :adopted ->
        {:link, ~p"/store/#{app.id}/files"}

      app && app.source == :compose ->
        {:link, ~p"/store/#{app.id}/edit"}

      app ->
        {:link, ~p"/store/#{app.id}"}

      container.compose_project ->
        :adopt

      true ->
        {:note,
         "Docker can't change the ports of a container. Create it again with other ones to change them."}
    end
  end

  # An icon above its name, like in the dock
  defp action_class do
    "flex min-h-[64px] flex-col items-center justify-center gap-1 px-2 text-[13px] font-medium " <>
      "hover:bg-ink/[.12] focus-visible:-outline-offset-2 " <>
      "disabled:cursor-not-allowed disabled:opacity-45 disabled:hover:bg-transparent"
  end

  defp filters, do: @filters

  defp filter(containers, "all"), do: containers
  defp filter(containers, "running"), do: Enum.filter(containers, &running?/1)
  defp filter(containers, "stopped"), do: Enum.reject(containers, &running?/1)

  defp running?(container), do: Container.state(container) == :running

  defp port_text(container) do
    case Container.web_port(container) || Enum.find(container.ports, & &1.host_port) do
      nil -> "–"
      port -> port.host_port
    end
  end

  defp summary(container) do
    case {Container.state(container), Container.problem(container)} do
      {:crashing, _} -> "Keeps restarting. Check the logs below."
      {_, :failed} -> "Stopped with an error. Check the logs below."
      {_, :unhealthy} -> "Running, but its health check is failing."
      {:running, _} -> running_summary(port_text(container))
      {:stopped, _} -> "Stopped"
      {:busy, _} -> status_label(container)
    end
  end

  defp running_summary("–"), do: "Running"
  defp running_summary(port), do: "Running on port #{port}"

  # Docker lists a port once for IPv4 and once for IPv6
  defp all_ports(container) do
    container.ports
    |> Enum.map(fn port ->
      published = if port.host_port, do: "#{port.host_port} → ", else: ""
      "#{published}#{port.container_port}/#{port.protocol}"
    end)
    |> Enum.uniq()
  end
end
