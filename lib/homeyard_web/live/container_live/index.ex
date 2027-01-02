defmodule HomeyardWeb.ContainerLive.Index do
  use HomeyardWeb, :live_view

  import HomeyardWeb.AppIcon
  import HomeyardWeb.AppSettings, only: [progress: 1, failure: 1]
  import HomeyardWeb.ContainerLive.Components

  alias Homeyard.Apps
  alias Homeyard.Apps.Catalog
  alias Homeyard.Apps.ImageUpdates
  alias Homeyard.Apps.LinuxServer
  alias Homeyard.Containers
  alias Homeyard.Containers.Container
  alias Homeyard.Machine
  alias Homeyard.Terminals
  alias HomeyardWeb.AppPage
  alias HomeyardWeb.AppSettings
  alias HomeyardWeb.ContainerLive.Actions

  @refresh_after :timer.seconds(4)

  @filters [{"all", "All"}, {"running", "Running"}, {"stopped", "Not running"}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Actions.subscribe()
      Apps.subscribe()
      Terminals.subscribe()
    end

    {:ok,
     socket
     |> assign(
       active_tab: :manage,
       page_title: "Manage",
       terminals: length(Terminals.list()),
       filter: "all",
       collapsed: MapSet.new(),
       operations: Apps.list_operations(),
       # Why something that was done with an app failed
       errors: %{},
       # The app that updates were looked for, and how that went
       check: nil,
       # The app that the page is of, which stays while its containers are replaced
       app: nil,
       app_id: nil,
       pane: "details",
       stats: %{},
       selected_id: nil,
       selected: nil,
       # The service of the selected container, to find the one that replaces it
       service: nil,
       configure: nil,
       log_topic: nil,
       timer: nil
     )
     |> AppSettings.mount()
     |> AppPage.mount()
     |> load_updates()
     |> Actions.load()
     |> refresh()}
  end

  @impl true
  # The id is that of a container, or of an app. That of an app stays the same when its
  # containers are replaced, and also works without any.
  def handle_params(params, uri, socket) do
    socket =
      socket
      |> assign(host: URI.parse(uri).host, selected_id: params["id"], app_id: nil, service: nil)
      |> update(
        :pane,
        &if(params["pane"] in ["configure", "backups"], do: params["pane"], else: &1)
      )
      |> select()

    if missing?(socket.assigns) and in_store?(params["id"]),
      do: {:noreply, go_to_store(socket, params["id"])},
      else: {:noreply, socket}
  end

  defp missing?(%{selected_id: id, selected: selected, app: app}),
    do: id != nil and selected == nil and app == nil

  defp in_store?(id), do: Enum.any?(Apps.list_catalog() ++ Apps.list_backed_up(), &(&1.id == id))

  # So that the back button doesn't lead here, and then to the store again
  defp go_to_store(socket, id), do: push_navigate(socket, to: ~p"/store/#{id}", replace: true)

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket),
    do: {:noreply, assign(socket, :filter, filter)}

  def handle_event("toggle-project", %{"project" => project}, socket) do
    collapsed = socket.assigns.collapsed

    collapsed =
      if project in collapsed,
        do: MapSet.delete(collapsed, project),
        else: MapSet.put(collapsed, project)

    {:noreply, assign(socket, :collapsed, collapsed)}
  end

  def handle_event("pane", %{"pane" => pane}, socket),
    do: {:noreply, assign(socket, :pane, pane)}

  def handle_event("check-updates", _params, %{assigns: %{app: app, check: check}} = socket)
      when app != nil and not (is_tuple(check) and elem(check, 1) == :busy) do
    {:noreply,
     socket
     |> assign(:check, {app.id, :busy})
     |> start_async(:check, fn -> check_updates(app) end)}
  end

  # It was clicked twice, or the app is gone
  def handle_event("check-updates", _params, socket), do: {:noreply, socket}

  def handle_event(action, %{"id" => id}, socket) when action in ["start", "stop", "restart"] do
    :ok = Actions.run(action, id)
    {:noreply, socket}
  end

  def handle_event(action, %{"project" => project}, socket)
      when action in ["start-project", "stop-project"] do
    group = Enum.find(socket.assigns.groups, &(&1.project == project))

    cond do
      # It was removed
      group == nil ->
        {:noreply, socket}

      # There would be nothing left to start it again with
      action == "stop-project" and own?(group) ->
        {:noreply, socket}

      true ->
        action = if action == "start-project", do: :start, else: :stop
        socket = update(socket, :errors, &Map.delete(&1, group.operation_id))

        case Apps.change_project(action, project) do
          :ok -> {:noreply, socket}
          {:error, message} -> {:noreply, put_error(socket, group.operation_id, message)}
        end
    end
  end

  @impl true
  # Docker was reconnected, so status updates may have been missed
  def handle_info(:containers_refresh, socket),
    do: {:noreply, socket |> Actions.load() |> select()}

  def handle_info({:container_status_update, {id, status}}, socket),
    do: {:noreply, socket |> Actions.put_status(id, status) |> select() |> refresh()}

  def handle_info(:terminals_changed, socket),
    do: {:noreply, assign(socket, :terminals, length(Terminals.list()))}

  def handle_info({:app_progress, id, progress}, socket),
    do: {:noreply, update(socket, :operations, &Map.put(&1, id, progress))}

  # It can be installed again there, and has its backups
  def handle_info({:app_finished, id, :uninstall, :ok}, %{assigns: %{page: %{id: id}}} = socket),
    do: {:noreply, go_to_store(socket, id)}

  def handle_info({:app_finished, id, _action, result}, socket) do
    socket =
      socket
      |> update(:operations, &Map.delete(&1, id))
      |> load_updates()
      |> Actions.load()
      |> select()

    socket = if id == socket.assigns.page.id, do: load_page(socket), else: socket

    case result do
      {:error, message} ->
        {:noreply, put_error(socket, id, message)}

      :ok ->
        {:noreply, if(id == socket.assigns.settings.id, do: load_settings(socket), else: socket)}
    end
  end

  def handle_info(:catalog_changed, socket),
    do: {:noreply, socket |> load_updates() |> select()}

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

  def handle_async(:check, result, %{assigns: %{check: {id, _}}} = socket) do
    status =
      if match?({:ok, {:error, _}}, result) or match?({:exit, _}, result),
        do: :failed,
        else: :done

    {:noreply, socket |> assign(:check, {id, status}) |> load_updates()}
  end

  # Those of an app from the store are in the catalog, and for others the registry of
  # its images has them
  defp check_updates(%{source: :homeyard}), do: Catalog.refresh()
  defp check_updates(%{source: :linuxserver}), do: LinuxServer.refresh()
  defp check_updates(_app), do: ImageUpdates.check()

  defp load_updates(socket),
    do: assign(socket, updates: Apps.list_updates(), image_updates: ImageUpdates.list())

  # A newer refresh replaces one that is still running
  defp refresh(socket) do
    if connected?(socket) do
      containers = socket.assigns.containers

      socket
      |> cancel_timer()
      |> start_async(:refresh, fn ->
        # The stats are slow, so get the status after them to have it up to date
        stats = Containers.list_stats(containers)
        {stats, Actions.fetch()}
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

  defp select(socket) do
    %{containers: containers, selected_id: id, selected: previous, service: service} =
      socket.assigns

    apps = Apps.list_installed() ++ Apps.list_adopted()
    own = id && Enum.find(apps, &(&1.id == id))

    selected =
      id &&
        (Enum.find(containers, &(&1.id == id)) || (own && AppPage.main_container(containers, own)))

    app =
      cond do
        own -> own
        selected -> Apps.find_by_container(selected)
        true -> Enum.find(apps, &(&1.id == socket.assigns.app_id))
      end

    # The logs end when the container stops, so read them again once it started
    new_logs? =
      selected &&
        (is_nil(previous) or previous.id != selected.id or
           (selected.status == "running" and previous.status != "running"))

    socket =
      assign(socket,
        groups: group(containers, apps),
        selected: selected,
        service: if(selected, do: Container.compose_service(selected), else: service),
        page_title: (app && app.name) || (selected && selected.name) || "Manage",
        app: app,
        app_id: if(app, do: app.id, else: socket.assigns.app_id),
        configure: configure(selected, app)
      )
      |> select_app()

    socket = if new_logs?, do: assign(socket, :log_topic, Ecto.UUID.generate()), else: socket

    # Compose makes a new container for an update or other settings
    replacement =
      if id && !selected && service,
        do: Enum.find(containers, &(Container.compose_service(&1) == service))

    if replacement,
      do: push_patch(socket, to: ~p"/manage/#{replacement.id}", replace: true),
      else: socket
  end

  # What is filled in or opened stays there while the list is refreshed, and while the
  # containers are replaced to save it
  defp select_app(%{assigns: %{selected_id: id, selected: selected, app: app}} = socket) do
    shown = socket.assigns.page.id

    cond do
      app != nil and app.id != shown ->
        socket |> AppSettings.load(app.id, app) |> load_page()

      shown != nil and (id == nil or (selected != nil and app == nil)) ->
        socket |> AppSettings.load(nil, nil) |> AppPage.load(nil, nil)

      true ->
        socket
    end
  end

  defp load_page(%{assigns: %{app: nil}} = socket), do: socket
  defp load_page(%{assigns: %{app: app}} = socket), do: AppPage.load(socket, app.id, app)

  defp load_settings(%{assigns: %{settings: %{id: id}}} = socket) do
    case Enum.find(Apps.list_installed() ++ Apps.list_adopted(), &(&1.id == id)) do
      nil -> AppSettings.load(socket, nil, nil)
      app -> AppSettings.load(socket, id, app)
    end
  end

  # The containers of a Compose project together, unless it only has one
  defp group(containers, apps) do
    apps = Map.new(apps, &{Apps.project(&1), &1})

    containers
    |> Enum.group_by(&(&1.compose_project || {:none, &1.id}))
    |> Enum.map(fn
      {_key, [container]} ->
        %{
          project: nil,
          app: apps[container.compose_project],
          name: container.name,
          containers: [container]
        }

      {project, containers} ->
        %{
          project: project,
          app: apps[project],
          operation_id: Apps.operation_id(apps[project], project),
          name: if(app = apps[project], do: app.name, else: project),
          containers: Enum.sort_by(containers, &String.downcase(Container.service_name(&1)))
        }
    end)
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  # Where the settings of a container can be changed, which depends on who has them.
  # Docker can't change its ports, so it has to be created again for that.
  defp configure(nil, nil), do: nil

  defp configure(container, app) do
    cond do
      container && Machine.own_container?(container.id) ->
        {:note, "Homeyard can't change its own port. Change it where you started Homeyard."}

      app && app.source == :adopted ->
        {:link, ~p"/store/#{app.id}/files"}

      app && app.source == :compose ->
        {:link, ~p"/store/#{app.id}/edit"}

      app ->
        :settings

      container.compose_project ->
        :adopt

      true ->
        {:note,
         "Docker can't change the ports of a container. Create it again with other ones to change them."}
    end
  end

  # An app can be without containers, such as while they are replaced
  defp panes(selected, app, configure) do
    if(selected, do: [{"details", "Details"}, {"logs", "Logs"}], else: []) ++
      if(configurable?(configure), do: [{"configure", "Configure"}], else: []) ++
      if(app && app.source != :adopted, do: [{"backups", "Backups"}], else: [])
  end

  defp configurable?(configure), do: configure == :settings or match?({:link, _}, configure)

  # Another container or app may not have the one that was open
  defp pane(pane, panes) do
    if List.keymember?(panes, pane, 0) or panes == [],
      do: pane,
      else: panes |> hd() |> elem(0)
  end

  # Whether there is a newer version to install, and what to say about it
  defp update_status(nil, _updates, _image_updates), do: {false, nil}

  defp update_status(%{source: source, id: id}, _updates, image_updates)
       when source in [:compose, :adopted] do
    case image_updates[id] do
      nil -> {false, nil}
      [%{moved: true, version: nil}] -> {true, "A newer image is available"}
      [%{version: version}] -> {true, "Version #{version} is available"}
      updates -> {true, "#{length(updates)} updates are available"}
    end
  end

  defp update_status(%{id: id}, updates, _image_updates) do
    case updates[id] do
      nil -> {false, nil}
      # The page says why it can't be installed
      {status, new} -> {status == :available, "Version #{new.version} is available"}
    end
  end

  defp up_to_date_text(%{source: source}) when source in [:compose, :adopted],
    do: "Homeyard hasn't found a newer image."

  defp up_to_date_text(_app), do: "The store has no newer version."

  defp put_error(socket, id, message), do: update(socket, :errors, &Map.put(&1, id, message))

  defp own?(group), do: Enum.any?(group.containers, &Machine.own_container?(&1.id))

  # Some containers are only for a moment, such as to prepare a database. So an app
  # can be running without all of them.
  defp project_action(group) do
    if Enum.all?(group.containers, &(Container.state(&1) == :stopped)),
      do: "start",
      else: "stop"
  end

  # The containers of the same app or Compose project, to switch between them
  defp siblings(_groups, nil, nil), do: nil

  defp siblings(groups, selected, app) do
    project = if app, do: Apps.project(app), else: selected.compose_project
    Enum.find(groups, &(&1.project != nil and &1.project == project))
  end

  defp filters, do: @filters

  defp filter(containers, "all"), do: containers
  defp filter(containers, "running"), do: Enum.filter(containers, &running?/1)
  defp filter(containers, "stopped"), do: Enum.reject(containers, &running?/1)

  defp running?(container), do: Container.state(container) == :running

  defp row_name(%{project: nil}, container), do: container.name
  defp row_name(_group, container), do: Container.service_name(container)

  # Also counts those that the filter leaves out
  defp running_text(%{containers: containers}),
    do: "#{Enum.count(containers, &running?/1)} of #{length(containers)} running"

  defp app_summary(_selected, %{} = group) do
    case problems(group) do
      0 -> running_text(group)
      count -> "#{running_text(group)}, #{problems_text(count)}"
    end
  end

  defp app_summary(nil, nil), do: "It has no containers now"
  defp app_summary(selected, nil), do: summary(selected)

  defp problems(%{containers: containers}), do: Enum.count(containers, &Container.problem/1)

  defp problems_text(1), do: "1 needs attention"
  defp problems_text(count), do: "#{count} need attention"

  defp port_text(container) do
    case Container.web_port(container) || Enum.find(container.ports, & &1.host_port) do
      nil -> "–"
      port -> port.host_port
    end
  end

  defp summary(container) do
    case {Container.state(container), Container.problem(container)} do
      {:crashing, _} -> "Keeps restarting. Check its logs."
      {_, :failed} -> "Stopped with an error. Check its logs."
      {_, :unhealthy} -> "Running, but its health check is failing."
      {:running, _} -> running_summary(port_text(container))
      {:stopped, _} -> "Stopped"
      {:busy, _} -> status_label(container)
    end
  end

  attr :container, Container, required: true

  defp container_actions(assigns) do
    ~H"""
    <.container_button container={@container} />
    <.button
      type="button"
      variant="secondary"
      phx-click="restart"
      phx-value-id={@container.id}
      disabled={Container.state(@container) not in [:running, :crashing]}
    >
      Restart
    </.button>
    <a
      :if={running?(@container)}
      id="open-terminal"
      href={~p"/terminal?#{[container: @container.id]}"}
      phx-hook="TerminalWindowHook"
      data-container={@container.id}
      class={button_class("secondary")}
    >
      Terminal
    </a>
    <%!-- Keeps its place, so the others don't move when the app stops --%>
    <.button :if={!running?(@container)} type="button" variant="secondary" disabled>
      Terminal
    </.button>
    """
  end

  attr :group, :map, required: true
  attr :operation, :any, required: true

  # Starts or stops all containers of an app
  defp group_button(assigns) do
    assigns = assign(assigns, :action, project_action(assigns.group))

    ~H"""
    <.start_stop
      action={@action}
      label={@operation && HomeyardWeb.StoreLive.Index.progress_text(@operation)}
      name={@group.name}
      phx-click={"#{@action}-project"}
      phx-value-project={@group.project}
      disabled={@operation != nil or (@action == "stop" and own?(@group))}
    />
    """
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
