defmodule HomeyardWeb.StoreLive.Index do
  use HomeyardWeb, :live_view

  import HomeyardWeb.AppIcon
  import HomeyardWeb.AppSettings, only: [progress: 1, failure: 1]
  import HomeyardWeb.ContainerLive.Components, only: [format_bytes: 1]

  alias Homeyard.Apps
  alias Homeyard.Apps.Adopted
  alias Homeyard.Apps.App
  alias Homeyard.Apps.Catalog
  alias Homeyard.Apps.ImageUpdates
  alias Homeyard.Apps.LinuxServer
  alias HomeyardWeb.AppPage
  alias HomeyardWeb.AppSettings
  alias HomeyardWeb.ContainerLive.Actions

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
       screenshot: nil,
       # Whether the page before it in the browser is the same one without it
       screenshot_back?: false,
       search: "",
       category: "web",
       source: "all",
       refresh: nil
     )
     |> AppSettings.mount()
     |> AppPage.mount()
     |> load_apps()
     |> Actions.load()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    same_app? = params["id"] != nil and params["id"] == socket.assigns[:selected_id]

    # What was filled in for the app stays when only a screenshot is opened or closed
    if same_app? and params["image"] != socket.assigns.screenshot do
      opened? = socket.assigns.screenshot == nil
      {:noreply, assign(socket, screenshot: params["image"], screenshot_back?: opened?)}
    else
      open(params, socket)
    end
  end

  defp open(%{"id" => id} = params, socket) do
    socket =
      assign(socket, selected_id: id, screenshot: params["image"], screenshot_back?: false)

    cond do
      managed?(socket.assigns, id) -> {:noreply, go_to_manage(socket)}
      selected(socket.assigns) == nil -> {:noreply, push_patch(socket, to: ~p"/store")}
      true -> {:noreply, load_selected(socket)}
    end
  end

  defp open(_params, socket) do
    {:noreply,
     socket
     |> assign(selected_id: nil, screenshot: nil, screenshot_back?: false)
     |> load_selected()}
  end

  # So that the back button doesn't lead here, and then to Manage again
  defp go_to_manage(%{assigns: %{selected_id: id}} = socket),
    do: push_navigate(socket, to: ~p"/manage/#{id}", replace: true)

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
       Apps.install(
         id,
         socket.assigns.settings.mounts,
         socket.assigns.settings.port,
         socket.assigns.settings.env,
         socket.assigns.settings.gpu?
       )
     )}
  end

  def handle_event("update-all", _params, socket) do
    {:noreply,
     Enum.reduce(updatable(socket.assigns), socket, fn app, socket ->
       socket |> clear_error(app.id) |> put_result(app.id, Apps.update(app.id))
     end)}
  end

  def handle_event("close-screenshot", _params, socket) do
    case socket.assigns do
      # Already going back, as with Escape pressed twice
      %{screenshot_back?: nil} ->
        {:noreply, socket}

      # So that the back button doesn't open it again
      %{screenshot_back?: true} ->
        {:noreply, socket |> assign(:screenshot_back?, nil) |> push_event("history-back", %{})}

      %{selected_id: id} ->
        {:noreply, push_patch(socket, to: ~p"/store/#{id}", replace: true)}
    end
  end

  @impl true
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
      |> Actions.load()

    selected? = id == socket.assigns.selected_id

    case result do
      {:error, message} ->
        {:noreply, update(socket, :errors, &Map.put(&1, id, message))}

      :ok when selected? ->
        {:noreply,
         if(managed?(socket.assigns, id), do: go_to_manage(socket), else: load_selected(socket))}

      :ok ->
        {:noreply, socket}
    end
  end

  def handle_info(:catalog_changed, socket), do: {:noreply, load_apps(socket)}

  def handle_info(:containers_refresh, socket), do: {:noreply, Actions.load(socket)}

  def handle_info({:container_status_update, {id, status}}, socket),
    do: {:noreply, Actions.put_status(socket, id, status)}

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
      |> Enum.sort_by(&{&1.source != :homeyard, String.downcase(&1.name)})

    assign(socket,
      apps: apps,
      catalog: Catalog.status(),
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

  defp refresh_text(nil), do: "Homeyard looks for new apps and versions once a day."
  defp refresh_text(:busy), do: "Looking for new apps and versions…"
  defp refresh_text(:changed), do: "The apps of Homeyard were updated."
  defp refresh_text(:unchanged), do: "The apps of Homeyard are up to date."
  defp refresh_text(:failed), do: "The apps of Homeyard couldn't be downloaded. The log says why."

  defp category_options(apps) do
    desktop = App.desktop_category()
    categories = apps |> Enum.flat_map(& &1.categories) |> Enum.uniq() |> Enum.sort()

    [{"Web apps", "web"}] ++
      if(desktop in categories, do: [{desktop, desktop}], else: []) ++
      for(category <- categories, category != desktop, do: {category, category})
  end

  defp clear_error(socket, id), do: update(socket, :errors, &Map.delete(&1, id))

  defp load_selected(%{assigns: %{selected_id: id}} = socket) do
    socket
    |> AppSettings.load(id, nil, selected(socket.assigns))
    |> AppPage.load(id, nil)
  end

  # Whether it has a page in Manage
  defp managed?(%{installed: installed, apps: apps}, id),
    do: is_map_key(installed, id) or Enum.any?(apps, &(&1.id == id and &1.source == :adopted))

  # Of the apps that have their page in Manage, where these aren't shown
  defp failures(%{errors: errors, apps: apps} = assigns) do
    for app <- apps, error = errors[app.id], managed?(assigns, app.id), do: {app, error}
  end

  attr :id, :string, required: true
  attr :managed?, :boolean, required: true
  attr :rest, :global
  slot :inner_block, required: true

  defp app_link(assigns) do
    ~H"""
    <.link
      navigate={if @managed?, do: ~p"/manage/#{@id}"}
      patch={if !@managed?, do: ~p"/store/#{@id}"}
      id={"app-#{@id}"}
      {@rest}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  defp put_result(socket, _id, :ok), do: socket

  defp put_result(socket, id, {:error, message}) when is_binary(message),
    do: update(socket, :errors, &Map.put(&1, id, message))

  # The page was out of date, such as when another one was used to install it
  defp put_result(socket, _id, {:error, _reason}), do: load_apps(socket)

  defp selected(assigns), do: Enum.find(assigns.apps, &(&1.id == assigns.selected_id))

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        selected: selected(assigns),
        visible: visible(assigns),
        updatable: updatable(assigns),
        outdated: outdated(assigns),
        failures: failures(assigns),
        projects: if(assigns.selected_id, do: [], else: Adopted.list_projects(assigns.containers))
      )

    ~H"""
    <main class="panel flex w-full max-w-[1296px] flex-col gap-5 px-5 py-6 sm:px-7">
      <p :if={@docker_error} role="alert" class="card px-5 py-4 text-warn">
        Can't reach Docker. Check that it is running and that Homeyard may use its socket.
      </p>

      <.details
        :if={@selected}
        app={@selected}
        operation={@operations[@selected.id]}
        error={@errors[@selected.id]}
        page={@page}
        settings={@settings}
      />

      <AppSettings.picker :if={@selected} settings={@settings} />

      <.screenshot
        :for={screenshot <- (@selected && @selected.screenshots) || []}
        :if={screenshot.file == @screenshot}
        app={@selected}
        screenshot={screenshot}
      />

      <div :if={!@selected}>
        <div class="flex flex-wrap items-center gap-x-6 gap-y-3">
          <h1 class="text-[30px] font-semibold leading-tight tracking-[-0.01em]">Store</h1>
          <form
            id="store-filter"
            phx-change="filter"
            phx-submit="filter"
            class="grid w-full grid-cols-2 gap-3 sm:grid-cols-[1fr_1fr_auto] lg:flex lg:w-auto lg:flex-1 lg:justify-end"
          >
            <input
              type="search"
              name="search"
              value={@search}
              phx-debounce="150"
              placeholder="Search all apps"
              aria-label="Search all apps"
              autocomplete="off"
              class="col-span-full min-h-[44px] min-w-0 rounded-xl border-ink/30 bg-ink/10 text-ink placeholder:text-soft lg:flex-[0_1_280px]"
            />
            <select
              name="category"
              aria-label="Category"
              class="min-h-[44px] min-w-0 rounded-xl border-ink/30 bg-field text-ink"
            >
              {Phoenix.HTML.Form.options_for_select(category_options(@apps), @category)}
            </select>
            <select
              name="source"
              aria-label="Source"
              class="min-h-[44px] min-w-0 rounded-xl border-ink/30 bg-field text-ink"
            >
              {Phoenix.HTML.Form.options_for_select(source_options(), @source)}
            </select>
            <.link
              navigate={~p"/store/new"}
              class={[button_class("secondary"), "col-span-full sm:col-span-1"]}
            >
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
                navigate={~p"/manage/#{app.id}"}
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
        <.failure
          :for={{app, error} <- @failures}
          title={"Something went wrong with #{app.name}"}
          error={error}
          class="mt-5"
        />
        <section
          :if={@projects != []}
          id="adopt"
          class="card mt-5 flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
        >
          <p class="min-w-0 flex-[1_1_300px]">
            {if length(@projects) == 1,
              do: "1 Compose app on this machine isn't",
              else: "#{length(@projects)} Compose apps on this machine aren't"} managed by Homeyard.
          </p>
          <.link navigate={~p"/store/adopt"} class={button_class("secondary")}>Adopt apps</.link>
        </section>
        <section
          :if={@catalog != :ready}
          id="catalog-status"
          role="status"
          class="card mt-5 flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
        >
          <p :if={@catalog == :downloading or @refresh == :busy}>Downloading the app catalog…</p>
          <p
            :if={@catalog == :failed and @refresh != :busy}
            class="min-w-0 flex-[1_1_300px] text-warn"
          >
            Homeyard couldn't download the app catalog. Check that this server has internet. Homeyard
            tries again every minute.
          </p>
          <.button
            :if={@catalog == :failed and @refresh != :busy}
            type="button"
            variant="secondary"
            phx-click="refresh-catalog"
          >
            Try again
          </.button>
        </section>
        <p :if={@visible == [] and @catalog == :ready} class="mt-5 text-soft">No apps found.</p>
        <div class="mt-5 grid grid-cols-[repeat(auto-fill,minmax(min(340px,100%),1fr))] gap-4">
          <.app_link
            :for={app <- @visible}
            id={app.id}
            managed?={app.source == :adopted or is_map_key(@installed, app.id)}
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
          </.app_link>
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
  attr :page, :map, required: true
  attr :settings, :map, required: true

  # An app that isn't installed. Once it is, it has its page in Manage.
  defp details(assigns) do
    assigns = assign(assigns, :usable?, App.supported?(assigns.app))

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
          :if={@app.source != :compose && @usable?}
          type="button"
          class="min-w-[110px]"
          phx-click="install"
          phx-value-id={@app.id}
        >
          Install
        </.button>
      </div>
    </div>

    <.progress :if={@operation} operation={@operation} />
    <.failure :if={@error} error={@error} />
    <p :if={!@usable?} id="unsupported" class="card px-5 py-4">
      {@app.name} needs version {@app.requires_homeyard} of Homeyard or newer. Update Homeyard to install it.
    </p>

    <ul
      :if={@app.screenshots != []}
      id="screenshots"
      aria-label={"Screenshots of #{@app.name}"}
      class="flex snap-x gap-4 overflow-x-auto pb-2"
    >
      <li :for={screenshot <- @app.screenshots} class="w-[min(560px,86%)] flex-none snap-start">
        <button
          type="button"
          phx-click={JS.push_focus() |> JS.patch(~p"/store/#{@app.id}?#{[image: screenshot.file]}")}
          aria-haspopup="dialog"
          class="block w-full cursor-zoom-in rounded-xl"
        >
          <img
            src={screenshot_path(@app, screenshot)}
            alt={screenshot.text}
            loading="lazy"
            width="1280"
            height="800"
            class="h-auto w-full rounded-xl border border-ink/20"
          />
        </button>
      </li>
    </ul>

    <p :if={@app.note} class="card px-5 py-4">{@app.note}</p>
    <AppSettings.settings
      :if={@usable?}
      app={@app}
      installed={nil}
      operation={@operation}
      settings={@settings}
    />

    <AppPage.backups app={@app} installed?={false} operation={@operation} page={@page} />
    <AppPage.about app={@app} />
    """
  end

  attr :app, Apps.App, required: true

  # Those that were made for Homeyard stand out
  defp source(assigns) do
    ~H"""
    <span
      :if={@app.source == :homeyard}
      class="rounded-full bg-accent px-2.5 py-0.5 text-[12.5px] text-on-accent"
    >
      Homeyard
    </span>
    <span :if={@app.source == :linuxserver} class="font-normal text-soft">
      {AppPage.source_name(@app)}
    </span>
    """
  end

  defp source_options,
    do: [{"All sources", "all"}, {"Homeyard", "homeyard"}, {"LinuxServer.io", "linuxserver"}]

  attr :app, App, required: true
  attr :screenshot, :map, required: true

  defp screenshot(assigns) do
    ~H"""
    <.modal id="screenshot" show image on_cancel={JS.push("close-screenshot")}>
      <h2 id="screenshot-title" class="pb-3 pl-1 pr-10 font-semibold">{@screenshot.text}</h2>
      <img
        src={screenshot_path(@app, @screenshot)}
        alt=""
        width="1280"
        height="800"
        class="h-auto w-full rounded-xl border border-ink/20"
      />
    </.modal>
    """
  end

  defp screenshot_path(app, screenshot),
    do:
      ~p"/catalog/#{app.id}/#{screenshot.file}?#{[v: App.screenshot_version(app, screenshot.file)]}"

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
