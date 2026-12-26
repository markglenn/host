defmodule HostWeb.StoreLive.Index do
  use HostWeb, :live_view

  import HostWeb.AppIcon
  import HostWeb.ContainerLive.Components, only: [app_url: 2]

  alias Host.Apps
  alias Host.Apps.App
  alias Host.Containers.Container
  alias HostWeb.ContainerLive.Actions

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
       show_password: false,
       search: "",
       category: "web"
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
        show_password: false
      )

    if params["id"] && is_nil(selected(socket.assigns)),
      do: {:noreply, push_patch(socket, to: ~p"/store")},
      else: {:noreply, socket}
  end

  @impl true
  def handle_event("filter", %{"search" => search, "category" => category}, socket),
    do: {:noreply, assign(socket, search: search, category: category)}

  def handle_event("install", %{"id" => id}, socket) do
    {:noreply, socket |> clear_error(id) |> put_result(Apps.install(id))}
  end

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
     |> put_result(Apps.uninstall(id, delete_data: data == "delete"))}
  end

  def handle_event("show-password", _params, socket),
    do: {:noreply, assign(socket, :show_password, true)}

  @impl true
  def handle_info({:app_progress, id, progress}, socket),
    do: {:noreply, update(socket, :operations, &Map.put(&1, id, progress))}

  def handle_info({:app_finished, id, _action, result}, socket) do
    socket = socket |> update(:operations, &Map.delete(&1, id)) |> load_apps() |> Actions.load()

    case result do
      :ok -> {:noreply, socket}
      {:error, message} -> {:noreply, update(socket, :errors, &Map.put(&1, id, message))}
    end
  end

  def handle_info(:catalog_changed, socket), do: {:noreply, load_apps(socket)}

  def handle_info(:containers_refresh, socket), do: {:noreply, Actions.load(socket)}

  def handle_info({:container_status_update, {id, status}}, socket),
    do: {:noreply, Actions.put_status(socket, id, status)}

  defp load_apps(socket) do
    installed = Apps.list_installed()

    # An app that left the catalog can still be opened and uninstalled
    apps =
      (Apps.list_catalog() ++ installed)
      |> Enum.uniq_by(& &1.id)
      |> Enum.sort_by(&String.downcase(&1.name))

    assign(socket, apps: apps, installed: Map.new(installed, &{&1.id, &1}))
  end

  # A search is for every app, whichever category is selected
  defp visible(%{search: search, category: category, apps: apps}) do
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

  defp category_options(apps) do
    desktop = App.desktop_category()
    categories = apps |> Enum.flat_map(& &1.categories) |> Enum.uniq() |> Enum.sort()

    [{"Web apps", "web"}] ++
      if(desktop in categories, do: [{desktop, desktop}], else: []) ++
      for(category <- categories, category != desktop, do: {category, category})
  end

  defp clear_error(socket, id), do: update(socket, :errors, &Map.delete(&1, id))

  defp put_result(socket, :ok), do: socket

  # The page was out of date, such as when another one was used to install it
  defp put_result(socket, {:error, _reason}), do: load_apps(socket)

  defp selected(assigns), do: Enum.find(assigns.apps, &(&1.id == assigns.selected_id))

  defp container(containers, app) do
    project = Apps.project(app.id)
    Enum.find(containers, &(&1.compose_project == project and not Container.helper?(&1)))
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, selected: selected(assigns), visible: visible(assigns))

    ~H"""
    <main class="panel flex w-full max-w-[1296px] flex-col gap-5 px-5 py-6 sm:px-7">
      <p :if={@docker_error} role="alert" class="card px-5 py-4 text-warn">
        Can't reach Docker. Check that it is running and that Host may use its socket.
      </p>

      <.details
        :if={@selected}
        app={@selected}
        installed={@installed[@selected.id]}
        operation={@operations[@selected.id]}
        error={@errors[@selected.id]}
        container={container(@containers, @selected)}
        host={@host}
        confirm_uninstall={@confirm_uninstall}
        show_password={@show_password}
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
              class="min-h-[44px] min-w-0 flex-[0_1_280px] rounded-xl border-white/30 bg-white/10 text-white placeholder:text-soft"
            />
            <select
              name="category"
              aria-label="Category"
              class="min-h-[44px] rounded-xl border-white/30 bg-[#1d2c3f] text-white"
            >
              {Phoenix.HTML.Form.options_for_select(category_options(@apps), @category)}
            </select>
          </form>
        </div>
        <p :if={@visible == []} class="mt-5 text-soft">No apps found.</p>
        <div class="mt-5 grid grid-cols-[repeat(auto-fill,minmax(min(340px,100%),1fr))] gap-4">
          <.link
            :for={app <- @visible}
            id={"app-#{app.id}"}
            patch={~p"/store/#{app.id}"}
            class="card flex items-center gap-5 p-5 hover:bg-white/[.12]"
          >
            <span class="-m-3 flex-none scale-[.72]">
              <.app_icon name={app.name} image={app.id} logo={app.logo} />
            </span>
            <span class="min-w-0">
              <span class="block text-lg font-semibold">{app.name}</span>
              <span class="line-clamp-2 text-soft">{app.tagline}</span>
              <span class="mt-1.5 block text-sm font-medium">
                <%= cond do %>
                  <% operation = @operations[app.id] -> %>
                    {progress_text(operation)}
                  <% @errors[app.id] -> %>
                    <span class="text-warn">Something went wrong</span>
                  <% @installed[app.id] -> %>
                    <span class="text-ok">Installed</span>
                  <% true -> %>
                <% end %>
              </span>
            </span>
          </.link>
        </div>
      </div>
    </main>
    """
  end

  attr :app, Apps.App, required: true
  attr :installed, :any, required: true
  attr :operation, :any, required: true
  attr :error, :any, required: true
  attr :container, :any, required: true
  attr :host, :string, required: true
  attr :confirm_uninstall, :boolean, required: true
  attr :show_password, :boolean, required: true

  defp details(assigns) do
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
          :if={!@installed}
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
          navigate={~p"/containers/#{@container.id}"}
          class={button_class("secondary")}
        >
          Manage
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

    <div :if={@operation} role="status" class="card px-5 py-4">
      <p class="font-medium">{progress_text(@operation)}</p>
      <div class="mt-3 h-2 overflow-hidden rounded-full bg-white/20">
        <div
          class={["h-full rounded-full bg-ok", !@operation.percent && "animate-pulse"]}
          style={"width: #{@operation.percent || 100}%"}
        />
      </div>
    </div>

    <div :if={@error} role="alert" class="card px-5 py-4">
      <p class="font-medium text-warn">Something went wrong</p>
      <p class="mt-1 font-mono text-sm [overflow-wrap:anywhere]">{@error}</p>
    </div>

    <section
      :if={@confirm_uninstall && @installed && !@operation}
      aria-label={"Uninstall #{@app.name}"}
      class="card px-5 py-4"
    >
      <h2 class="font-semibold">Uninstall {@app.name}?</h2>
      <p class="mt-1 text-soft">
        If you keep its data, it is there again when you reinstall the app. Deleted data can't be restored.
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
    <p :if={@app.folders != []} class="card px-5 py-4">
      This app can work with folders on this machine, but the store can't connect them yet: <span class="font-mono text-sm">{Enum.join(@app.folders, ", ")}</span>.
    </p>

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
      <span :if={@app.source == :linuxserver} class="ml-4">From LinuxServer.io</span>
    </p>
    """
  end

  defp progress_text(%{step: :preparing}), do: "Preparing…"
  defp progress_text(%{step: :downloading, percent: percent}), do: "Downloading… #{percent}%"
  defp progress_text(%{step: :starting}), do: "Starting…"
  defp progress_text(%{step: :removing}), do: "Uninstalling…"
end
