defmodule HostWeb.StoreLive.Index do
  use HostWeb, :live_view

  import HostWeb.AppIcon
  import HostWeb.ContainerLive.Components, only: [app_url: 2, format_bytes: 1]

  alias Host.Apps
  alias Host.Apps.Adopted
  alias Host.Apps.App
  alias Host.Apps.Backup
  alias Host.Apps.Catalog
  alias Host.Apps.Environment
  alias Host.Apps.ImageUpdates
  alias Host.Apps.LinuxServer
  alias Host.Containers.Container
  alias Host.Home
  alias Host.Widgets
  alias HostWeb.ContainerLive.Actions
  alias HostWeb.HomeLive.WidgetForm

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Apps.subscribe()
      Actions.subscribe()
    end

    {:ok,
     socket
     |> assign(
       active_tab: :store,
       page_title: "Store",
       operations: Apps.list_operations(),
       errors: %{},
       confirm_uninstall: false,
       confirm_restore: nil,
       backups: [],
       changed: nil,
       show_password: false,
       mounts: %{},
       port: "",
       env: %{},
       picking: nil,
       moving: nil,
       old_volumes: %{},
       widgets: [],
       widget: nil,
       widget_added: nil,
       search: "",
       category: "web",
       source: "all",
       refresh: nil
     )
     |> load_apps()
     |> Actions.load()}
  end

  @impl true
  def handle_params(params, uri, socket) do
    socket =
      assign(socket,
        host: URI.parse(uri).host,
        selected_id: params["id"],
        confirm_uninstall: false,
        confirm_restore: nil,
        show_password: false,
        widget: nil,
        widget_added: nil
      )

    if params["id"] && is_nil(selected(socket.assigns)),
      do: {:noreply, push_patch(socket, to: ~p"/store")},
      else:
        {:noreply, socket |> load_mounts() |> load_backups() |> load_changed() |> load_widgets()}
  end

  @impl true
  def handle_event("filter", %{"search" => search, "category" => category} = params, socket) do
    source = params["source"] || socket.assigns.source
    {:noreply, assign(socket, search: search, category: category, source: source)}
  end

  def handle_event("refresh-catalog", _params, socket) do
    {:noreply, socket |> assign(:refresh, :busy) |> start_async(:refresh, &refresh/0)}
  end

  def handle_event("install", %{"id" => id}, socket) do
    {:noreply,
     socket
     |> clear_error(id)
     |> put_result(
       id,
       Apps.install(id, socket.assigns.mounts, socket.assigns.port, socket.assigns.env)
     )}
  end

  def handle_event("set-port", %{"port" => port}, socket),
    do: {:noreply, assign(socket, :port, port)}

  def handle_event("set-env", %{"env" => env}, socket) when is_map(env),
    do: {:noreply, assign(socket, :env, env)}

  def handle_event("save-env", %{"env" => env}, %{assigns: %{selected_id: id}} = socket)
      when is_map(env) do
    {:noreply,
     socket |> assign(:env, env) |> clear_error(id) |> put_result(id, Apps.change_values(id, env))}
  end

  def handle_event("save-port", %{"port" => port}, %{assigns: %{selected_id: id}} = socket) do
    socket = assign(socket, :port, port)

    if is_map_key(socket.assigns.installed, id),
      do: {:noreply, socket |> clear_error(id) |> put_result(id, Apps.change_port(id, port))},
      else: {:noreply, socket}
  end

  def handle_event("update", %{"id" => id} = params, socket) do
    result = Apps.update(id, backup: params["backup"] != "false")
    {:noreply, socket |> clear_error(id) |> put_result(id, result)}
  end

  def handle_event("update-images", %{"id" => id} = params, socket) do
    result = Apps.update_images(id, backup: params["backup"] != "false")
    {:noreply, socket |> clear_error(id) |> put_result(id, result)}
  end

  def handle_event("update-all", _params, socket) do
    {:noreply,
     Enum.reduce(updatable(socket.assigns), socket, fn app, socket ->
       socket |> clear_error(app.id) |> put_result(app.id, Apps.update(app.id))
     end)}
  end

  def handle_event("pick-folder", %{"target" => target}, socket),
    do: {:noreply, assign(socket, :picking, target)}

  def handle_event("close-picker", _params, socket),
    do: {:noreply, assign(socket, :picking, nil)}

  def handle_event("remove-folder", %{"target" => target}, socket),
    do: {:noreply, update(socket, :mounts, &Map.delete(&1, target))}

  def handle_event("connect-folders", %{"id" => id}, socket) do
    {:noreply,
     socket |> clear_error(id) |> put_result(id, Apps.connect_folders(id, socket.assigns.mounts))}
  end

  def handle_event("cancel-move", _params, socket), do: {:noreply, assign(socket, :moving, nil)}

  def handle_event("move-folder", %{"id" => id}, %{assigns: %{moving: {target, path}}} = socket) do
    {:noreply,
     socket
     |> clear_error(id)
     |> assign(:moving, nil)
     |> put_result(id, Apps.move_folder(id, target, path))}
  end

  # It was clicked twice
  def handle_event("move-folder", _params, socket), do: {:noreply, socket}

  def handle_event("delete-old-volume", %{"id" => id, "target" => target}, socket) do
    result = Apps.delete_old_volume(id, target)
    {:noreply, socket |> clear_error(id) |> put_result(id, result) |> load_old_volumes()}
  end

  def handle_event("add-widget", %{"kind" => kind}, socket),
    do: {:noreply, assign(socket, :widget, kind)}

  def handle_event("close-widget-form", _params, socket),
    do: {:noreply, assign(socket, :widget, nil)}

  def handle_event("confirm-uninstall", _params, socket),
    do: {:noreply, assign(socket, :confirm_uninstall, true)}

  def handle_event("cancel-uninstall", _params, socket),
    do: {:noreply, assign(socket, :confirm_uninstall, false)}

  def handle_event("uninstall", %{"id" => id, "data" => data}, socket)
      when data in ["keep", "delete"] do
    {:noreply,
     socket
     |> clear_error(id)
     |> assign(:confirm_uninstall, false)
     |> put_result(id, Apps.uninstall(id, delete_data: data == "delete"))}
  end

  def handle_event("backup", %{"id" => id}, socket),
    do: {:noreply, socket |> clear_error(id) |> put_result(id, Apps.backup(id))}

  def handle_event("confirm-restore", %{"backup" => backup}, socket),
    do: {:noreply, assign(socket, :confirm_restore, backup)}

  def handle_event("cancel-restore", _params, socket),
    do: {:noreply, assign(socket, :confirm_restore, nil)}

  def handle_event("restore", %{"id" => id, "backup" => backup}, socket) do
    {:noreply,
     socket
     |> clear_error(id)
     |> assign(:confirm_restore, nil)
     |> put_result(id, Apps.restore(id, backup))
     |> load_backups()}
  end

  def handle_event("delete-backup", %{"id" => id, "backup" => backup}, socket) do
    Apps.delete_backup(id, backup)
    {:noreply, load_backups(socket)}
  end

  def handle_event("update-adopted", %{"id" => id}, socket),
    do: {:noreply, socket |> clear_error(id) |> put_result(id, Adopted.change(id))}

  def handle_event("release", %{"id" => id}, socket) do
    case Adopted.release(id) do
      :ok -> {:noreply, push_navigate(socket, to: ~p"/store")}
      error -> {:noreply, put_result(socket, id, error)}
    end
  end

  def handle_event("show-password", _params, socket),
    do: {:noreply, assign(socket, :show_password, true)}

  @impl true
  def handle_async(:changed, {:ok, result}, socket),
    do: {:noreply, assign(socket, :changed, result)}

  def handle_async(:changed, {:exit, _reason}, socket), do: {:noreply, socket}

  def handle_async(:refresh, {:ok, {:ok, result}}, socket),
    do: {:noreply, assign(socket, :refresh, result)}

  # The log says why
  def handle_async(:refresh, _failed, socket), do: {:noreply, assign(socket, :refresh, :failed)}

  @impl true
  def handle_info({:app_progress, id, progress}, socket),
    do: {:noreply, update(socket, :operations, &Map.put(&1, id, progress))}

  def handle_info({:app_finished, id, _action, result}, socket) do
    socket =
      socket
      |> update(:operations, &Map.delete(&1, id))
      |> load_apps()
      |> load_backups()
      |> Actions.load()
      |> load_changed()
      |> load_widgets()

    case result do
      :ok ->
        {:noreply, if(id == socket.assigns.selected_id, do: load_mounts(socket), else: socket)}

      {:error, message} ->
        {:noreply, update(socket, :errors, &Map.put(&1, id, message))}
    end
  end

  def handle_info({:widget_saved, id}, socket) do
    Home.add(id)
    {:noreply, socket |> assign(widget: nil, widget_added: Widgets.get(id)) |> load_widgets()}
  end

  # The app's own files have to go along, which is only done after asking
  def handle_info({:folder_picked, target, path}, socket) do
    app = socket.assigns.installed[socket.assigns.selected_id]

    if app && Enum.any?(app.folders, &(&1.path == target and &1.data)),
      do: {:noreply, assign(socket, picking: nil, moving: {target, path})},
      else: pick_folder(socket, target, path)
  end

  def handle_info(:catalog_changed, socket), do: {:noreply, load_apps(socket)}

  def handle_info(:containers_refresh, socket), do: {:noreply, Actions.load(socket)}

  def handle_info({:container_status_update, {id, status}}, socket),
    do: {:noreply, Actions.put_status(socket, id, status)}

  defp pick_folder(socket, target, path),
    do: {:noreply, socket |> assign(:picking, nil) |> update(:mounts, &Map.put(&1, target, path))}

  defp load_apps(socket) do
    installed = Apps.list_installed()

    available = Map.new(Apps.list_available(), &{{&1.source, &1.id}, &1})

    # An installed app is shown as its own source has it. One that isn't in the
    # catalog can still be opened and uninstalled, and its backups can be restored
    # after that
    apps =
      (Enum.map(installed, &(available[{&1.source, &1.id}] || &1)) ++
         Apps.list_catalog() ++ Apps.list_adopted() ++ Apps.list_backed_up())
      |> Enum.uniq_by(& &1.id)
      |> Enum.sort_by(&{&1.source != :host, String.downcase(&1.name)})

    assign(socket,
      apps: apps,
      installed: Map.new(installed, &{&1.id, &1}),
      updates: Apps.list_updates(),
      image_updates: ImageUpdates.list()
    )
  end

  defp refresh do
    result = Catalog.refresh()
    # Logs it when this fails
    LinuxServer.refresh()
    ImageUpdates.check()
    result
  end

  # The apps that can be updated and aren't being changed already
  defp updatable(%{apps: apps, updates: updates, operations: operations}) do
    Enum.filter(apps, fn app ->
      match?({:available, _}, updates[app.id]) and not is_map_key(operations, app.id)
    end)
  end

  # Those that aren't from the store, and have a newer image. They are updated one by
  # one, as that can need a change to their file.
  defp outdated(%{apps: apps, image_updates: updates, operations: operations}) do
    Enum.filter(apps, fn app ->
      app.source in [:compose, :adopted] and is_map_key(updates, app.id) and
        not is_map_key(operations, app.id)
    end)
  end

  # A search is for every app, whichever category is selected
  defp visible(%{search: search, category: category, source: source, apps: apps}) do
    apps = Enum.filter(apps, &(source == "all" or to_string(&1.source) == source))

    case String.trim(search) do
      "" -> Enum.filter(apps, &in_category?(&1, category))
      search -> Enum.filter(apps, &matches?(&1, String.downcase(search)))
    end
  end

  defp in_category?(app, "web"), do: App.desktop_category() not in app.categories
  defp in_category?(app, category), do: category in app.categories

  defp matches?(app, search) do
    [app.name, app.tagline | app.categories]
    |> Enum.any?(&(&1 |> String.downcase() |> String.contains?(search)))
  end

  defp updates_text(1), do: "1 update"
  defp updates_text(count), do: "#{count} updates"

  defp refresh_text(nil), do: "Host looks for new apps and versions once a day."
  defp refresh_text(:busy), do: "Looking for new apps and versions…"
  defp refresh_text(:changed), do: "The apps of Host were updated."
  defp refresh_text(:unchanged), do: "The apps of Host are up to date."
  defp refresh_text(:failed), do: "The apps of Host couldn't be downloaded. The log says why."

  defp category_options(apps) do
    desktop = App.desktop_category()
    categories = apps |> Enum.flat_map(& &1.categories) |> Enum.uniq() |> Enum.sort()

    [{"Web apps", "web"}] ++
      if(desktop in categories, do: [{desktop, desktop}], else: []) ++
      for(category <- categories, category != desktop, do: {category, category})
  end

  defp clear_error(socket, id), do: update(socket, :errors, &Map.delete(&1, id))

  # Until the user changes them, the folders are those that are connected
  defp load_mounts(socket) do
    app = socket.assigns.installed[socket.assigns.selected_id]

    assign(socket,
      mounts: connected(socket.assigns),
      port: (app && Apps.port(app)) || "",
      env: if(app, do: Apps.values(app), else: %{}),
      picking: nil,
      moving: nil
    )
    |> load_old_volumes()
  end

  # Only for a page that is open, as Docker is asked for them
  defp load_old_volumes(socket) do
    app = connected?(socket) && socket.assigns.installed[socket.assigns.selected_id]
    assign(socket, :old_volumes, if(app, do: Apps.old_volumes(app), else: %{}))
  end

  defp load_widgets(socket) do
    app = selected(socket.assigns)
    there? = app && (app.source == :adopted or is_map_key(socket.assigns.installed, app.id))
    assign(socket, :widgets, if(there?, do: Widgets.for_app(app.id), else: []))
  end

  defp connected(%{installed: installed, selected_id: id}) do
    if app = installed[id],
      do: Apps.connected_folders(app),
      # Data that was kept is only of use with the files that belong to it
      else: Map.filter(Apps.kept_folders(id || ""), fn {_target, path} -> path end)
  end

  # Where Host can reach an app, as far as it is known
  defp app_address(container, host), do: container && app_url(container, host)

  defp moving_to({target, path}, target), do: path
  defp moving_to(_moving, _target), do: nil

  defp kept_message(nil),
    do: "Docker still has its files from before. With a folder, the app would start without them."

  defp kept_message(path),
    do: "Its files from before are in #{path}. Only pick another folder if you moved them there."

  defp load_backups(%{assigns: %{selected_id: nil}} = socket), do: assign(socket, :backups, [])

  defp load_backups(%{assigns: %{selected_id: id}} = socket),
    do: assign(socket, :backups, Apps.list_backups(id))

  # Compose has to read the files for this
  defp load_changed(socket) do
    app = selected(socket.assigns)
    socket = socket |> cancel_async(:changed) |> assign(:changed, nil)

    if app && app.source == :adopted && connected?(socket),
      do: start_async(socket, :changed, fn -> Adopted.list_changed(app) end),
      else: socket
  end

  defp put_result(socket, _id, :ok), do: socket

  defp put_result(socket, id, {:error, message}) when is_binary(message),
    do: update(socket, :errors, &Map.put(&1, id, message))

  # The page was out of date, such as when another one was used to install it
  defp put_result(socket, _id, {:error, _reason}), do: load_apps(socket)

  defp selected(assigns), do: Enum.find(assigns.apps, &(&1.id == assigns.selected_id))

  defp container(containers, app) do
    project = Apps.project(app)

    containers =
      Enum.filter(containers, &(&1.compose_project == project and not Container.helper?(&1)))

    # Those of others have no label that says which one is opened
    Enum.find(containers, List.first(containers), &Container.web_port/1)
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        selected: selected(assigns),
        visible: visible(assigns),
        updatable: updatable(assigns),
        outdated: outdated(assigns),
        projects: if(assigns.selected_id, do: [], else: Adopted.list_projects(assigns.containers))
      )

    ~H"""
    <main class="panel flex w-full max-w-[1296px] flex-col gap-5 px-5 py-6 sm:px-7">
      <p :if={@docker_error} role="alert" class="card px-5 py-4 text-warn">
        Can't reach Docker. Check that it is running and that Host may use its socket.
      </p>

      <.adopted
        :if={@selected && @selected.source == :adopted}
        app={@selected}
        operation={@operations[@selected.id]}
        error={@errors[@selected.id]}
        changed={@changed}
        image_updates={@image_updates[@selected.id] || []}
        container={container(@containers, @selected)}
        host={@host}
        widgets={@widgets}
        widget_added={@widget_added}
      />

      <.details
        :if={@selected && @selected.source != :adopted}
        app={@selected}
        installed={@installed[@selected.id]}
        operation={@operations[@selected.id]}
        update={@updates[@selected.id]}
        image_updates={@image_updates[@selected.id] || []}
        error={@errors[@selected.id]}
        container={container(@containers, @selected)}
        host={@host}
        widgets={@widgets}
        widget_added={@widget_added}
        confirm_uninstall={@confirm_uninstall}
        confirm_restore={@confirm_restore}
        backups={@backups}
        show_password={@show_password}
        mounts={@mounts}
        moving={@moving}
        old_volumes={@old_volumes}
        port={@port}
        env={@env}
      />

      <.live_component
        :if={@selected && @widget}
        module={WidgetForm}
        id="widget-form"
        instance={nil}
        kind={@widget}
        url={app_address(container(@containers, @selected), @host)}
      />

      <.live_component
        :if={@selected && @picking}
        module={HostWeb.StoreLive.FolderPicker}
        id="folder-picker"
        target={@picking}
        path={@mounts[@picking]}
      />

      <div :if={!@selected}>
        <div class="flex flex-wrap items-center gap-x-6 gap-y-3">
          <h1 class="text-[30px] font-semibold leading-tight tracking-[-0.01em]">Store</h1>
          <form
            id="store-filter"
            phx-change="filter"
            phx-submit="filter"
            class="flex flex-1 flex-wrap justify-end gap-3"
          >
            <input
              type="search"
              name="search"
              value={@search}
              phx-debounce="150"
              placeholder="Search all apps"
              aria-label="Search all apps"
              autocomplete="off"
              class="min-h-[44px] min-w-0 flex-[0_1_280px] rounded-xl border-ink/30 bg-ink/10 text-ink placeholder:text-soft"
            />
            <select
              name="category"
              aria-label="Category"
              class="min-h-[44px] rounded-xl border-ink/30 bg-field text-ink"
            >
              {Phoenix.HTML.Form.options_for_select(category_options(@apps), @category)}
            </select>
            <select
              name="source"
              aria-label="Source"
              class="min-h-[44px] rounded-xl border-ink/30 bg-field text-ink"
            >
              {Phoenix.HTML.Form.options_for_select(source_options(), @source)}
            </select>
            <.link navigate={~p"/store/new"} class={button_class("secondary")}>
              Add from a Compose file
            </.link>
          </form>
        </div>
        <section
          :if={@updatable != [] or @outdated != []}
          id="updates"
          class="card mt-5 flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
        >
          <div class="min-w-0 flex-[1_1_300px]">
            <h2 class="font-semibold">
              {updates_text(length(@updatable) + length(@outdated))} available
            </h2>
            <p class="mt-1">
              <.link
                :for={app <- @updatable ++ @outdated}
                patch={~p"/store/#{app.id}"}
                class="mr-4 inline-flex min-h-[32px] items-center underline"
              >
                {app.name}
              </.link>
            </p>
          </div>
          <.button :if={@updatable != []} type="button" phx-click="update-all">
            {if @outdated == [], do: "Update all", else: "Update those from the store"}
          </.button>
        </section>
        <section
          :if={@projects != []}
          id="adopt"
          class="card mt-5 flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
        >
          <p class="min-w-0 flex-[1_1_300px]">
            {if length(@projects) == 1,
              do: "1 Compose app on this machine isn't",
              else: "#{length(@projects)} Compose apps on this machine aren't"} managed by Host.
          </p>
          <.link navigate={~p"/store/adopt"} class={button_class("secondary")}>Adopt apps</.link>
        </section>
        <p :if={@visible == []} class="mt-5 text-soft">No apps found.</p>
        <div class="mt-5 grid grid-cols-[repeat(auto-fill,minmax(min(340px,100%),1fr))] gap-4">
          <.link
            :for={app <- @visible}
            id={"app-#{app.id}"}
            patch={~p"/store/#{app.id}"}
            class="card flex items-center gap-5 p-5 hover:bg-ink/[.12]"
          >
            <span class="-m-3 flex-none scale-[.72]">
              <.app_icon name={app.name} image={app.id} logo={app.logo} />
            </span>
            <span class="min-w-0">
              <span class="block text-lg font-semibold">{app.name}</span>
              <span class="line-clamp-2 text-soft">{app.tagline}</span>
              <span class="mt-1.5 flex flex-wrap items-center gap-x-3 gap-y-1 text-sm font-medium">
                <.source app={app} />
                <%= cond do %>
                  <% operation = @operations[app.id] -> %>
                    {progress_text(operation)}
                  <% @errors[app.id] -> %>
                    <span class="text-warn">Something went wrong</span>
                  <% match?({:available, _}, @updates[app.id]) or
                       (app.source in [:compose, :adopted] and @image_updates[app.id]) -> %>
                    <span class="text-warn">Update available</span>
                  <% app.source == :adopted -> %>
                    <span class="text-ok">Adopted</span>
                  <% @installed[app.id] -> %>
                    <span class="text-ok">Installed</span>
                  <% true -> %>
                <% end %>
              </span>
            </span>
          </.link>
        </div>
        <p id="refresh" class="mt-6 text-center text-sm text-soft">
          <span role="status">{refresh_text(@refresh)}</span>
          <button
            :if={@refresh != :busy}
            type="button"
            phx-click="refresh-catalog"
            class="min-h-[44px] font-medium underline"
          >
            Check for updates
          </button>
        </p>
      </div>
    </main>
    """
  end

  attr :app, Apps.App, required: true
  attr :operation, :any, required: true
  attr :error, :any, required: true
  attr :changed, :any, required: true, doc: "the result of `Adopted.list_changed/1`"
  attr :image_updates, :list, required: true
  attr :container, :any, required: true
  attr :host, :string, required: true
  attr :widgets, :list, required: true, doc: "those that can be offered"
  attr :widget_added, :any, required: true

  # An app that Host didn't install. Its files are somewhere else.
  defp adopted(assigns) do
    ~H"""
    <.link patch={~p"/store"} class="inline-flex min-h-[44px] items-center gap-1 self-start text-soft">
      <.icon name="hero-chevron-left-mini" /> Store
    </.link>
    <div class="flex flex-wrap items-center gap-x-7 gap-y-5">
      <.app_icon name={@app.name} image={(@container && @container.image) || @app.id} />
      <div class="min-w-0 flex-[1_1_300px]">
        <h1 class="text-[30px] font-semibold leading-tight tracking-[-0.01em]">{@app.name}</h1>
        <p class="mt-1 text-lg text-soft [overflow-wrap:anywhere]">{@app.tagline}</p>
      </div>
      <div :if={!@operation} class="flex flex-wrap gap-2">
        <a
          :if={url = @container && app_url(@container, @host)}
          href={url}
          target="_blank"
          rel="noopener"
          class={button_class("primary")}
        >
          Open
        </a>
        <.link
          :if={@container}
          navigate={~p"/manage/#{@container.id}"}
          class={button_class("secondary")}
        >
          Manage
        </.link>
        <.link navigate={~p"/store/#{@app.id}/files"} class={button_class("secondary")}>
          Edit files
        </.link>
      </div>
    </div>

    <.progress :if={@operation} operation={@operation} />
    <.failure :if={@error} error={@error} />

    <section
      :if={!@operation}
      id="update"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold">
          {if @image_updates == [], do: "Update", else: "Update available"}
        </h2>
        <.image_updates updates={@image_updates} edit={~p"/store/#{@app.id}/files"} />
        <p class="mt-1 max-w-[70ch] text-soft">
          Downloads the newest images for the versions in the Compose file, and restarts what changed.
        </p>
        <p :if={match?({:ok, [_ | _]}, @changed)} class="mt-1 max-w-[70ch]">
          The files aren't the same as when it was started. Updating also applies that to {@changed
          |> elem(1)
          |> Enum.join(", ")}.
        </p>
        <p
          :if={match?({:error, _}, @changed)}
          class="mt-1 max-w-[70ch] text-warn [overflow-wrap:anywhere]"
        >
          {elem(@changed, 1)}
        </p>
      </div>
      <.button type="button" phx-click="update-adopted" phx-value-id={@app.id}>Update</.button>
    </section>

    <section
      :if={!@operation}
      id="release"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold">Stop managing</h2>
        <p class="mt-1 max-w-[70ch] text-soft">
          {@app.name} keeps running, and its files stay as they are. You can adopt it again later.
        </p>
      </div>
      <.button type="button" variant="secondary" phx-click="release" phx-value-id={@app.id}>
        Stop managing
      </.button>
    </section>

    <.widget_offer :if={!@operation} app={@app} widgets={@widgets} added={@widget_added} />

    <p class="max-w-[70ch] text-soft">Host can't make backups of adopted apps yet.</p>
    """
  end

  attr :app, Apps.App, required: true
  attr :widgets, :list, required: true
  attr :added, :any, required: true

  defp widget_offer(assigns) do
    ~H"""
    <section :if={@widgets != [] or @added} id="widgets" class="card px-5 py-4">
      <h2 class="font-semibold">{@app.name} on your home screen</h2>
      <p :if={@added} role="status" class="mt-1">
        {@added.title} is on your <.link navigate={~p"/"} class="underline">home screen</.link>.
      </p>
      <ul :if={@widgets != []} class="mt-2 divide-y divide-ink/10">
        <li :for={widget <- @widgets} class="flex flex-wrap items-center gap-x-5 gap-y-1 py-2">
          <div class="min-w-0 flex-[1_1_300px]">
            <p class="font-medium">{widget.name}</p>
            <p class="text-sm text-soft">{widget.description}</p>
          </div>
          <.button
            type="button"
            variant="secondary"
            phx-click="add-widget"
            phx-value-kind={widget.id}
            aria-label={"Add the widget #{widget.name}"}
          >
            Add widget
          </.button>
        </li>
      </ul>
    </section>
    """
  end

  attr :updates, :list, required: true, doc: "those of `ImageUpdates.list/0`"
  attr :edit, :string, required: true, doc: "where the Compose file can be changed"

  defp image_updates(assigns) do
    ~H"""
    <ul :if={@updates != []} id="image-updates" class="my-2 max-w-[70ch] space-y-2">
      <li :for={update <- @updates} class="[overflow-wrap:anywhere]">
        <span class="block font-mono text-sm">{update.image}</span>
        <span :if={update.moved}>There is a newer image of this.</span>
        <span :if={update.version}>
          Version {update.version} is out.
          <span :if={update.major}>It is a big step, so read what changed first.</span>
          <.link navigate={@edit} class="whitespace-nowrap underline">Change the file</.link>
        </span>
        <a
          :if={update.changes_url}
          href={update.changes_url}
          target="_blank"
          rel="noopener"
          class="ml-1 whitespace-nowrap underline"
        >
          What's new
        </a>
      </li>
    </ul>
    """
  end

  attr :operation, :map, required: true

  defp progress(assigns) do
    ~H"""
    <div role="status" class="card px-5 py-4">
      <p class="font-medium">{progress_text(@operation)}</p>
      <div class="mt-3 h-2 overflow-hidden rounded-full bg-ink/20">
        <div
          class={["h-full rounded-full bg-ok", !@operation.percent && "animate-pulse"]}
          style={"width: #{@operation.percent || 100}%"}
        />
      </div>
    </div>
    """
  end

  attr :error, :string, required: true

  defp failure(assigns) do
    ~H"""
    <div role="alert" class="card px-5 py-4">
      <p class="font-medium text-warn">Something went wrong</p>
      <p class="mt-1 whitespace-pre-line font-mono text-sm [overflow-wrap:anywhere]">{@error}</p>
    </div>
    """
  end

  attr :app, Apps.App, required: true
  attr :installed, :any, required: true
  attr :operation, :any, required: true
  attr :update, :any, required: true
  attr :image_updates, :list, required: true
  attr :error, :any, required: true
  attr :container, :any, required: true
  attr :host, :string, required: true
  attr :widgets, :list, required: true, doc: "those that can be offered"
  attr :widget_added, :any, required: true
  attr :confirm_uninstall, :boolean, required: true
  attr :confirm_restore, :string, required: true
  attr :backups, :list, required: true
  attr :show_password, :boolean, required: true
  attr :mounts, :map, required: true
  attr :moving, :any, required: true, doc: "the folder in the app, and where its files will go"
  attr :old_volumes, :map, required: true
  attr :port, :string, required: true, doc: "as it is filled in"
  attr :env, :map, required: true, doc: "as it is filled in"

  defp details(assigns) do
    assigns =
      assign(
        assigns,
        :mounts_changed,
        assigns.installed && assigns.mounts != Apps.connected_folders(assigns.installed)
      )

    assigns =
      assign(assigns,
        usable?: assigns.installed != nil or App.supported?(assigns.app),
        kept_folders: if(assigns.installed, do: %{}, else: Apps.kept_folders(assigns.app.id))
      )

    ~H"""
    <.link patch={~p"/store"} class="inline-flex min-h-[44px] items-center gap-1 self-start text-soft">
      <.icon name="hero-chevron-left-mini" /> Store
    </.link>
    <div class="flex flex-wrap items-center gap-x-7 gap-y-5">
      <.app_icon name={@app.name} image={@app.id} logo={@app.logo} />
      <div class="min-w-0 flex-[1_1_300px]">
        <h1 class="text-[30px] font-semibold leading-tight tracking-[-0.01em]">{@app.name}</h1>
        <p class="mt-1 text-lg text-soft">{@app.tagline}</p>
      </div>
      <div :if={!@operation} class="flex flex-wrap gap-2">
        <.button
          :if={!@installed && @app.source != :compose && App.supported?(@app)}
          type="button"
          class="min-w-[110px]"
          phx-click="install"
          phx-value-id={@app.id}
        >
          Install
        </.button>
        <a
          :if={url = @installed && @container && app_url(@container, @host)}
          href={url}
          target="_blank"
          rel="noopener"
          class={button_class("primary")}
        >
          Open
        </a>
        <.link
          :if={@installed && @container}
          navigate={~p"/manage/#{@container.id}"}
          class={button_class("secondary")}
        >
          Manage
        </.link>
        <.link
          :if={@installed && @installed.source == :compose}
          navigate={~p"/store/#{@app.id}/edit"}
          class={button_class("secondary")}
        >
          Edit
        </.link>
        <.button
          :if={@installed}
          type="button"
          variant="secondary"
          phx-click="confirm-uninstall"
        >
          Uninstall
        </.button>
      </div>
    </div>

    <.progress :if={@operation} operation={@operation} />
    <.failure :if={@error} error={@error} />
    <p :if={!@usable?} id="unsupported" class="card px-5 py-4">
      {@app.name} needs version {@app.requires_host} of Host or newer. Update Host to install it.
    </p>

    <ul
      :if={!@installed && @app.screenshots != []}
      id="screenshots"
      aria-label={"Screenshots of #{@app.name}"}
      class="flex snap-x gap-4 overflow-x-auto pb-2"
    >
      <li :for={screenshot <- @app.screenshots} class="w-[min(560px,86%)] flex-none snap-start">
        <a href={screenshot_path(@app, screenshot)} target="_blank" class="block">
          <img
            src={screenshot_path(@app, screenshot)}
            alt={screenshot.text}
            loading="lazy"
            width="1280"
            height="800"
            class="h-auto w-full rounded-xl border border-ink/20"
          />
        </a>
      </li>
    </ul>

    <section
      :if={@update && !@operation}
      id="update"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <% {status, new} = @update %>
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold">Version {new.version} is available</h2>
        <p :if={status == :available} class="mt-1 max-w-[70ch] text-soft">
          Your settings, folders and data are kept. {@app.name} stops while Host makes a backup first, and goes back to version {@installed.version} if the new one doesn't start.
          <span :for={{_target, path} <- Apps.connected_data(@installed)}>
            The files in {path} aren't in that backup.
          </span>
        </p>
        <p :if={status == :blocked} class="mt-1 max-w-[70ch] text-soft">
          You have version {@installed.version}. {@app.name} can't skip a major version, so the
          store can't update it.
        </p>
        <p :if={status == :unsupported} class="mt-1 max-w-[70ch] text-soft">
          It needs version {new.requires_host} of Host or newer, so update Host first.
        </p>
        <a
          :if={new.changes_url}
          href={new.changes_url}
          target="_blank"
          rel="noopener"
          class="mt-1 inline-flex min-h-[32px] items-center underline"
        >
          What's new
        </a>
      </div>
      <div :if={status == :available} class="flex flex-col items-center gap-1">
        <.button type="button" phx-click="update" phx-value-id={@app.id}>Update</.button>
        <button
          type="button"
          phx-click="update"
          phx-value-id={@app.id}
          phx-value-backup="false"
          data-confirm={"Update without a backup? If the new version doesn't work, #{@app.name} may not be able to read its data anymore."}
          class="min-h-[32px] text-sm text-soft underline underline-offset-4"
        >
          Skip the backup
        </button>
      </div>
    </section>

    <section
      :if={@installed && @installed.source == :compose && @image_updates != [] && !@operation}
      id="update"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold">Update available</h2>
        <.image_updates updates={@image_updates} edit={~p"/store/#{@app.id}/edit"} />
        <p :if={Enum.any?(@image_updates, & &1.moved)} class="mt-1 max-w-[70ch] text-soft">
          Updating downloads the newest images for the versions in the Compose file. {@app.name} stops while Host makes a backup first, and goes back to that if it doesn't start.
        </p>
      </div>
      <div :if={Enum.any?(@image_updates, & &1.moved)} class="flex flex-col items-center gap-1">
        <.button type="button" phx-click="update-images" phx-value-id={@app.id}>Update</.button>
        <button
          type="button"
          phx-click="update-images"
          phx-value-id={@app.id}
          phx-value-backup="false"
          data-confirm={"Update without a backup? If the new version doesn't work, #{@app.name} may not be able to read its data anymore."}
          class="min-h-[32px] text-sm text-soft underline underline-offset-4"
        >
          Skip the backup
        </button>
      </div>
    </section>

    <section
      :if={@confirm_uninstall && @installed && !@operation}
      aria-label={"Uninstall #{@app.name}"}
      class="card px-5 py-4"
    >
      <h2 class="font-semibold">Uninstall {@app.name}?</h2>
      <p class="mt-1 text-soft">
        If you keep its data, it is there again when you reinstall the app. Deleted data is gone, except for what is in its backups.
        Those are kept, and folders that you connected are never deleted.
      </p>
      <div class="mt-4 flex flex-wrap gap-2">
        <.button type="button" phx-click="uninstall" phx-value-id={@app.id} phx-value-data="keep">
          Uninstall and keep data
        </.button>
        <.button
          type="button"
          variant="secondary"
          class="text-warn"
          phx-click="uninstall"
          phx-value-id={@app.id}
          phx-value-data="delete"
        >
          Uninstall and delete data
        </.button>
        <.button type="button" variant="secondary" phx-click="cancel-uninstall">Cancel</.button>
      </div>
    </section>

    <section :if={login = @installed && Apps.login(@installed)} class="card px-5 py-4">
      <h2 class="font-semibold">Sign in to {@app.name}</h2>
      <dl class="mt-2 grid grid-cols-[auto_1fr] items-center gap-x-5 gap-y-1">
        <dt :if={login.username != ""} class="text-soft">Username</dt>
        <dd :if={login.username != ""} class="font-mono text-sm">{login.username}</dd>
        <dt class="text-soft">Password</dt>
        <dd class="font-mono text-sm [overflow-wrap:anywhere]">
          <span :if={@show_password}>{login.password}</span>
          <button
            :if={!@show_password}
            type="button"
            phx-click="show-password"
            class="min-h-[44px] font-sans font-medium underline"
          >
            Show
          </button>
        </dd>
      </dl>
    </section>

    <p :if={@app.note} class="card px-5 py-4">{@app.note}</p>
    <.widget_offer :if={!@operation} app={@app} widgets={@widgets} added={@widget_added} />
    <section
      :if={@usable? && (@installed || @app).source != :compose}
      id="port"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold"><label for="port-input">Port</label></h2>
        <p class="mt-1 text-soft">
          The one on this machine that you open {@app.name} on.
          <span :if={!@installed}>
            Leave it empty for {@app.port}, or the next one that is free.
          </span>
        </p>
      </div>
      <form
        id="port-form"
        phx-change="set-port"
        phx-submit="save-port"
        autocomplete="off"
        class="flex flex-wrap gap-2"
      >
        <input
          type="text"
          inputmode="numeric"
          id="port-input"
          name="port"
          value={@port}
          placeholder={@app.port}
          maxlength="5"
          disabled={@operation != nil}
          class="min-h-[44px] w-[110px] rounded-xl border-ink/30 bg-field font-mono text-sm text-ink placeholder:text-soft"
        />
        <.button
          :if={@installed && !@operation && String.trim(@port) != Apps.port(@installed)}
          type="submit"
        >
          Save and restart
        </.button>
      </form>
    </section>
    <.environment
      :if={@usable? && (@installed || @app).source != :compose}
      app={@installed || @app}
      installed?={@installed != nil}
      env={@env}
      disabled={@operation != nil}
    />
    <section :if={(@installed || @app).folders != []} id="folders" class="card px-5 py-4">
      <% folders = (@installed || @app).folders %>
      <h2 class="font-semibold">Folders</h2>
      <p :if={Enum.all?(folders, & &1.data)} class="mt-1 text-soft">
        Where {@app.name} keeps its files on this machine.
      </p>
      <p :if={!Enum.all?(folders, & &1.data)} class="mt-1 text-soft">
        Connect folders on this machine to the ones {@app.name} uses. Give apps that work together,
        such as one that downloads and one that sorts, the same folder.
      </p>
      <ul class="mt-2 divide-y divide-ink/10">
        <li
          :for={%{path: target} = folder <- folders}
          class="flex flex-wrap items-center gap-x-5 gap-y-1 py-2"
        >
          <span class="w-[190px] font-mono text-sm [overflow-wrap:anywhere]">
            {target}
            <span :if={folder.read_only} class="font-sans text-soft">(only read)</span>
          </span>
          <span class={[
            "min-w-0 flex-[1_1_200px] [overflow-wrap:anywhere]",
            !@mounts[target] && "text-soft"
          ]}>
            {@mounts[target] || if folder.data, do: "Kept by Docker", else: "Not connected"}
          </span>
          <span :if={!@operation} class="flex gap-2">
            <.button
              :if={@mounts[target] && !(folder.data && @installed)}
              type="button"
              variant="secondary"
              phx-click="remove-folder"
              phx-value-target={target}
              aria-label={"Disconnect #{target}"}
            >
              Disconnect
            </.button>
            <.button
              type="button"
              variant="secondary"
              phx-click="pick-folder"
              phx-value-target={target}
              aria-label={
                if folder.data && @installed,
                  do: "Move the files of #{target}",
                  else: "Pick a folder for #{target}"
              }
            >
              {cond do
                folder.data && @installed -> "Move"
                @mounts[target] -> "Change"
                true -> "Pick"
              end}
            </.button>
          </span>
          <div class="w-full max-w-[70ch] text-sm text-soft">
            <p :if={folder.description}>{folder.description}</p>
            <p :if={folder.data && !@installed}>
              Leave it to Docker, or pick a folder. You can still move the files to a folder later.
            </p>
            <div
              :if={path = !@operation && moving_to(@moving, target)}
              id="confirm-move"
              class="my-2 rounded-xl border border-ink/20 px-4 py-3 text-base text-ink"
            >
              <p class="font-medium [overflow-wrap:anywhere]">
                Move the files of {@app.name} to {path}?
              </p>
              <p class="mt-1 text-soft">
                Host copies them, so there must be enough space for both. {@app.name} is stopped in the
                meantime, which can take long for many files. The old ones stay in {@mounts[target] ||
                  "Docker"} until you delete them. The new folder gets the same owner as the old one.
              </p>
              <div class="mt-3 flex flex-wrap gap-2">
                <.button type="button" phx-click="move-folder" phx-value-id={@app.id}>
                  Stop and move
                </.button>
                <.button type="button" variant="secondary" phx-click="cancel-move">Cancel</.button>
              </div>
            </div>
            <div
              :if={@old_volumes[target] && !@operation}
              class="mt-1 flex flex-wrap items-center gap-x-5 gap-y-1 text-ink"
            >
              <p class="min-w-0 flex-[1_1_300px]">
                Docker still has the files from before this folder was used. They take up space, also in backups.
              </p>
              <.button
                type="button"
                variant="secondary"
                phx-click="delete-old-volume"
                phx-value-id={@app.id}
                phx-value-target={target}
                data-confirm={"Delete the old files in Docker? Check first that #{@app.name} has everything in #{@mounts[target]}."}
              >
                Delete old files
              </.button>
            </div>
            <p :if={!@installed && folder.data && is_map_key(@kept_folders, target)} class="text-ink">
              {kept_message(@kept_folders[target])}
            </p>
          </div>
        </li>
      </ul>
      <.button
        :if={@mounts_changed && !@operation}
        type="button"
        class="mt-3"
        phx-click="connect-folders"
        phx-value-id={@app.id}
      >
        Save and restart {@app.name}
      </.button>
    </section>

    <section :if={@installed || @backups != []} id="backups" class="card px-5 py-4">
      <div class="flex flex-wrap items-center gap-x-5 gap-y-3">
        <div class="min-w-0 flex-[1_1_300px]">
          <h2 class="font-semibold">Backups</h2>
          <p class="mt-1 max-w-[70ch] text-soft">
            A backup has the data, settings and version of {@app.name}. {@app.name} stops while one is made.
            <span :if={(@installed || @app).folders != []}>
              Folders that you connected aren't in it, so back those up yourself.
            </span>
            <span :if={(@installed || @app).source == :compose}>
              Folders elsewhere on this machine aren't in it.
            </span>
          </p>
        </div>
        <.button
          :if={@installed && !@operation}
          type="button"
          variant="secondary"
          phx-click="backup"
          phx-value-id={@app.id}
        >
          Back up now
        </.button>
      </div>
      <ul :if={@backups != []} class="mt-3 divide-y divide-ink/10">
        <li :for={backup <- @backups} id={"backup-#{backup.id}"} class="py-2">
          <div class="flex flex-wrap items-center gap-x-5 gap-y-1">
            <div class="min-w-0 flex-[1_1_240px]">
              <time
                id={"backup-time-#{backup.id}"}
                phx-hook="LocalTimeHook"
                phx-update="ignore"
                datetime={DateTime.to_iso8601(backup.made_at)}
              >
                {Calendar.strftime(backup.made_at, "%Y-%m-%d %H:%M UTC")}
              </time>
              <p class="text-sm text-soft">
                Version {backup.version}, {backup_size(backup)}{backup_reason(backup.kind)}
              </p>
            </div>
            <span :if={!@operation && @confirm_restore != backup.id} class="flex gap-2">
              <.button
                type="button"
                variant="secondary"
                phx-click="confirm-restore"
                phx-value-backup={backup.id}
              >
                Restore
              </.button>
              <.button
                type="button"
                variant="secondary"
                phx-click="delete-backup"
                phx-value-id={@app.id}
                phx-value-backup={backup.id}
                data-confirm="Delete this backup? It can't be brought back."
              >
                Delete
              </.button>
            </span>
          </div>
          <div :if={!@operation && @confirm_restore == backup.id} class="pb-2 pt-1">
            <p class="max-w-[70ch]">
              <%= if @installed do %>
                {@app.name} goes back to how it was then. What changed since is replaced, but is backed up first.
              <% else %>
                {@app.name} is installed again, as it was then.
              <% end %>
            </p>
            <div class="mt-3 flex flex-wrap gap-2">
              <.button
                type="button"
                phx-click="restore"
                phx-value-id={@app.id}
                phx-value-backup={backup.id}
              >
                Restore this backup
              </.button>
              <.button type="button" variant="secondary" phx-click="cancel-restore">Cancel</.button>
            </div>
          </div>
        </li>
      </ul>
    </section>

    <p :if={@app.description} class="max-w-[70ch] text-base">{@app.description}</p>
    <p class="text-soft">
      Version {(@installed || @app).version}
      <a
        :if={@app.website}
        href={@app.website}
        target="_blank"
        rel="noopener"
        class="ml-4 underline"
      >
        Website
      </a>
      <a
        :if={@app.setup_url}
        href={@app.setup_url}
        target="_blank"
        rel="noopener"
        class="ml-4 underline"
      >
        Setup instructions
      </a>
      <span :if={name = source_name(@app)} class="ml-4">Packaged by {name}</span>
    </p>
    """
  end

  attr :app, Apps.App, required: true
  attr :installed?, :boolean, required: true
  attr :env, :map, required: true
  attr :disabled, :boolean, required: true

  defp environment(assigns) do
    {managed, entries} = assigns.app |> Environment.list() |> Enum.split_with(& &1.managed)
    groups = Enum.group_by(entries, & &1.group)

    assigns =
      assign(assigns,
        main: groups[:main] || [],
        more: [
          {"optional", "Not set by default", groups[:optional] || []},
          {"common", "User and timezone", groups[:common] || []}
        ],
        managed: managed,
        any?: managed != [] or entries != [],
        password?: Enum.any?(entries, &(&1.variable == "APP_PASSWORD")),
        kept?: !assigns.installed? && Apps.kept_values?(assigns.app.id),
        changed?: assigns.installed? && filled_in(assigns.env) != Apps.values(assigns.app),
        # Another one has other values, also when it is of the same app
        key: "#{assigns.app.id}-#{if assigns.installed?, do: "installed", else: "new"}"
      )

    ~H"""
    <section :if={@any?} id="environment" class="card px-5 py-4">
      <h2 class="font-semibold">Settings</h2>
      <p class="mt-1 max-w-[70ch] text-soft">
        The environment variables of {@app.name}. What you leave empty keeps its default.
        <span :if={@password? && !@installed?}>
          For the password, Host then makes a strong one, which you can see here once it is installed.
        </span>
      </p>
      <p :if={@kept?} class="mt-1 max-w-[70ch] text-soft">
        The data from before is still there, so what you leave empty is what it was then. {@app.name} may ignore a new password.
      </p>
      <p :if={@password? && @installed?} class="mt-1 max-w-[70ch] text-soft">
        Many apps only read their username and password the first time they start. If the new ones don't work, change them in {@app.name} itself.
      </p>
      <form
        id="environment-form"
        phx-change="set-env"
        phx-submit={if @installed?, do: "save-env", else: "set-env"}
        autocomplete="off"
      >
        <fieldset disabled={@disabled} class="contents">
          <div :if={@main != []} class="mt-3 grid gap-4 sm:grid-cols-2">
            <.env_field :for={entry <- @main} entry={entry} value={@env[entry.name]} />
          </div>
          <details
            :for={{id, title, entries} <- @more}
            :if={entries != []}
            id={"environment-#{id}-#{@key}"}
            class="mt-3"
            phx-update="ignore"
          >
            <summary class="min-h-[44px] cursor-pointer py-2.5 font-medium">
              {title} ({length(entries)})
            </summary>
            <div class="mt-1 grid gap-4 sm:grid-cols-2">
              <.env_field :for={entry <- entries} entry={entry} value={@env[entry.name]} />
            </div>
          </details>
          <.button :if={@changed? && !@disabled} type="submit" class="mt-3">
            Save and restart {@app.name}
          </.button>
        </fieldset>
      </form>
      <details
        :if={@managed != []}
        id={"environment-managed-#{@key}"}
        class="mt-3"
        phx-update="ignore"
      >
        <summary class="min-h-[44px] cursor-pointer py-2.5 font-medium">
          Managed by Host ({length(@managed)})
        </summary>
        <dl class="mt-1 grid gap-x-5 gap-y-2 sm:grid-cols-[auto_1fr]">
          <%= for entry <- @managed do %>
            <dt class="font-mono text-sm [overflow-wrap:anywhere]">{entry.name}</dt>
            <dd class="text-sm text-soft">{entry.managed}</dd>
          <% end %>
        </dl>
      </details>
    </section>
    """
  end

  defp filled_in(env), do: Map.reject(env, fn {_name, value} -> String.trim(value) == "" end)

  attr :entry, :map, required: true
  attr :value, :string, required: true

  defp env_field(assigns) do
    ~H"""
    <div class="min-w-0">
      <label
        for={"env-#{@entry.name}"}
        class="mb-1 block font-mono text-sm [overflow-wrap:anywhere]"
      >
        {@entry.name}
      </label>
      <input
        type={if @entry.secret?, do: "password", else: "text"}
        id={"env-#{@entry.name}"}
        name={"env[#{@entry.name}]"}
        value={@value}
        placeholder={env_placeholder(@entry)}
        aria-describedby={env_help(@entry) && "env-help-#{@entry.name}"}
        autocomplete={if @entry.secret?, do: "new-password", else: "off"}
        maxlength="1000"
        phx-debounce="200"
        class="min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink placeholder:text-soft"
      />
      <p
        :if={help = env_help(@entry)}
        id={"env-help-#{@entry.name}"}
        class="mt-1 text-sm text-soft [overflow-wrap:anywhere]"
      >
        {help}
      </p>
    </div>
    """
  end

  defp env_placeholder(%{variable: "APP_PASSWORD"}), do: "Made by Host"
  defp env_placeholder(%{group: :optional}), do: "Not set"
  defp env_placeholder(%{group: :common, name: name}), do: Apps.suggested_variables()[name]
  defp env_placeholder(%{default: default}), do: default

  # The default is already shown for those that have one
  defp env_help(%{group: :optional, example: example, description: description})
       when is_binary(example),
       do:
         String.trim(
           "#{String.replace(description || "", ~r/[^.]\z/, "\\0.")} Example: #{example}"
         )

  defp env_help(%{description: description}), do: if(description != "", do: description)

  attr :app, Apps.App, required: true

  # Those that were made for Host stand out
  defp source(assigns) do
    ~H"""
    <span
      :if={@app.source == :host}
      class="rounded-full bg-accent px-2.5 py-0.5 text-[12.5px] text-on-accent"
    >
      Host
    </span>
    <span :if={@app.source == :linuxserver} class="font-normal text-soft">
      {source_name(@app)}
    </span>
    """
  end

  defp source_name(%{source: :host}), do: "Host"
  defp source_name(%{source: :linuxserver}), do: "LinuxServer.io"
  defp source_name(_app), do: nil

  defp source_options,
    do: [{"All sources", "all"}, {"Host", "host"}, {"LinuxServer.io", "linuxserver"}]

  defp screenshot_path(app, screenshot),
    do: ~p"/catalog/#{app.id}/#{screenshot.file}?#{[v: app.version]}"

  defp backup_reason(:restore), do: ", made before restoring"
  defp backup_reason(:update), do: ", made before updating"
  defp backup_reason(:edit), do: ", made before editing"
  defp backup_reason(:manual), do: nil

  defp backup_size(backup) do
    case Backup.size(backup) do
      size when size < 1_000_000 -> "less than 1 MB"
      size -> format_bytes(size)
    end
  end

  @doc false
  def progress_text(%{step: :preparing}), do: "Preparing…"
  def progress_text(%{step: :downloading, percent: percent}), do: "Downloading… #{percent}%"
  def progress_text(%{step: :starting}), do: "Starting…"
  def progress_text(%{step: :restarting}), do: "Restarting…"
  def progress_text(%{step: :stopping}), do: "Stopping…"
  def progress_text(%{step: :saving, bytes: bytes}), do: "Backing up… #{format_bytes(bytes)}"
  def progress_text(%{step: :copying, bytes: bytes}), do: "Copying… #{format_bytes(bytes)}"
  def progress_text(%{step: :checking}), do: "Checking the backup…"
  def progress_text(%{step: :restoring, percent: percent}), do: "Restoring… #{percent}%"
  def progress_text(%{step: :removing}), do: "Uninstalling…"
end
