defmodule HomeyardWeb.WelcomeLive do
  @moduledoc """
  Guides the first visit, after the password: who can open apps, where files live, and
  what to install. Each question can be skipped, and is in the settings or the store too.
  """
  use HomeyardWeb, :live_view

  import HomeyardWeb.AppIcon
  import HomeyardWeb.AppSettings, only: [failure: 1, progress: 1]
  import HomeyardWeb.ContainerLive.Components, only: [app_url: 2, only_on_server?: 2]

  alias Homeyard.Apps
  alias Homeyard.Bundles
  alias Homeyard.Folders
  alias Homeyard.Metrics
  alias HomeyardWeb.AppPage
  alias HomeyardWeb.ContainerLive.Actions

  @questions ~w(access files apps)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Actions.subscribe()
      Apps.subscribe()
    end

    {:ok,
     socket
     |> assign(
       # There is nothing to go to yet
       dock?: false,
       page_title: "Welcome",
       chosen: [],
       # Why an app couldn't be installed
       errors: %{},
       operations: Apps.list_operations()
     )
     |> Actions.load()}
  end

  @impl true
  def handle_params(params, uri, socket) do
    step = params["step"] || "access"

    if step in @questions or step == "finish",
      do: {:noreply, socket |> assign(step: step, host: URI.parse(uri).host) |> load()},
      else: {:noreply, push_patch(socket, to: ~p"/welcome", replace: true)}
  end

  defp load(socket) do
    installed = Map.new(Apps.list_installed(), &{&1.id, &1})
    catalog = Map.new(Apps.list_catalog(), &{&1.id, &1})
    %{operations: operations, errors: errors} = socket.assigns

    # Also those of before the page was opened again
    apps =
      for id <- Bundles.app_ids(),
          is_map_key(installed, id) or is_map_key(operations, id) or is_map_key(errors, id),
          app = installed[id] || catalog[id],
          do: %{app: app, installed?: is_map_key(installed, id)}

    assign(socket,
      access: if(Apps.access_chosen?(), do: Apps.access()),
      files: Folders.files(),
      bundles: if(socket.assigns.step == "apps", do: Bundles.list(Metrics.sample()), else: []),
      apps: apps
    )
  end

  @impl true
  def handle_event("choose-access", %{"address" => address}, socket)
      when address in ["127.0.0.1", "0.0.0.0"] do
    :ok = Apps.put_access(address)
    {:noreply, push_patch(socket, to: next("access"))}
  end

  def handle_event("choose-apps", params, socket),
    do: {:noreply, assign(socket, :chosen, chosen(params))}

  def handle_event("install", params, socket) do
    ids = chosen(params)
    bundles = Enum.filter(socket.assigns.bundles, &(&1.id in ids))

    if bundles == [] do
      {:noreply, socket}
    else
      {:noreply,
       bundles
       |> Enum.flat_map(& &1.apps)
       |> Enum.uniq_by(& &1.id)
       |> Enum.reduce(socket, &install/2)
       |> push_patch(to: next("apps"))}
    end
  end

  def handle_event("retry", %{"id" => id}, socket) do
    app = Enum.find_value(socket.assigns.apps, &(&1.app.id == id && &1.app))
    {:noreply, if(app, do: app |> install(socket) |> load(), else: socket)}
  end

  defp chosen(%{"bundles" => ids}) when is_list(ids), do: ids
  defp chosen(_params), do: []

  defp install(app, socket) do
    socket = update(socket, :errors, &Map.delete(&1, app.id))

    case Apps.install(app.id, Apps.standard_folders(app)) do
      {:error, message} when is_binary(message) ->
        update(socket, :errors, &Map.put(&1, app.id, message))

      # It is being installed or there already, such as from another page
      _ ->
        assign(socket, :operations, Apps.list_operations())
    end
  end

  @impl true
  def handle_info({:files_chosen, _path}, socket),
    do: {:noreply, push_patch(socket, to: next("files"))}

  def handle_info({:app_progress, id, progress}, socket),
    do: {:noreply, socket |> update(:operations, &Map.put(&1, id, progress)) |> load()}

  def handle_info({:app_finished, id, _action, result}, socket) do
    socket = update(socket, :operations, &Map.delete(&1, id))

    socket =
      case result do
        {:error, message} -> update(socket, :errors, &Map.put(&1, id, message))
        :ok -> socket
      end

    {:noreply, socket |> Actions.load() |> load()}
  end

  def handle_info(:catalog_changed, socket), do: {:noreply, load(socket)}
  def handle_info(:containers_refresh, socket), do: {:noreply, Actions.load(socket)}

  def handle_info({:container_status_update, {id, status}}, socket),
    do: {:noreply, Actions.put_status(socket, id, status)}

  defp next("access"), do: ~p"/welcome/files"
  defp next("files"), do: ~p"/welcome/apps"
  defp next("apps"), do: ~p"/welcome/finish"

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :number, Enum.find_index(@questions, &(&1 == assigns.step)))

    ~H"""
    <main
      id="welcome"
      class="panel my-auto flex w-full max-w-[760px] flex-col gap-5 px-5 py-6 sm:px-8 sm:py-8"
    >
      <HomeyardWeb.Logo.logo class="h-12 self-start" />
      <p :if={@number} class="text-sm font-medium text-soft">Question {@number + 1} of 3</p>
      <.question {assigns} />
    </main>
    <HomeyardWeb.Layouts.about_links />
    """
  end

  defp question(%{step: "access"} = assigns) do
    ~H"""
    <.heading title="Who can open your apps?">
      This is about the apps that you install, and not about Homeyard itself. You can change it
      later under Settings, App access.
    </.heading>
    <div class="flex flex-col gap-3">
      <.access address="0.0.0.0" chosen={@access} name="Every device on my network">
        Your phone, TV and other computers can open them. So can anyone else who can reach this
        server.
      </.access>
      <.access address="127.0.0.1" chosen={@access} name="Only this server">
        The safest, for when you use a screen on the server itself, or a tunnel.
      </.access>
    </div>
    <.skip to={next("access")} done={@access != nil} />
    """
  end

  defp question(%{step: "files"} = assigns) do
    ~H"""
    <.live_component module={HomeyardWeb.FilesFolder} id="files-folder" chosen={@files} page? />
    <.skip to={next("files")} done={@files != nil} />
    """
  end

  defp question(%{step: "apps"} = assigns) do
    ~H"""
    <.heading title="What do you want to do?">
      Homeyard installs the apps for it. The store has many more, also for later.
    </.heading>
    <p :if={@docker_error} role="alert" class="card px-5 py-4 text-warn">
      Can't reach Docker. Check that it is running and that Homeyard may use its socket.
    </p>
    <p :if={@bundles == []} class="card px-5 py-4">
      There is nothing to suggest now. Homeyard may still be downloading its list of apps.
    </p>
    <form id="bundles" phx-change="choose-apps" phx-submit="install" class="flex flex-col gap-3">
      <label
        :for={bundle <- @bundles}
        class="card flex cursor-pointer items-start gap-4 px-5 py-4 hover:bg-ink/[.12]"
      >
        <input
          type="checkbox"
          name="bundles[]"
          value={bundle.id}
          checked={bundle.id in @chosen}
          class="mt-0.5 h-5 w-5 flex-none rounded border-ink/40 bg-field text-accent"
        />
        <span class="min-w-0">
          <span class="block font-semibold">{bundle.name}</span>
          <span class="block text-soft">{bundle.text}</span>
          <span class="mt-1 block text-sm text-soft">
            With {Enum.map_join(bundle.apps, " and ", & &1.name)}
          </span>
          <span :for={problem <- bundle.problems} class="mt-1 block text-sm text-warn">
            {problem}
          </span>
          <span
            :if={@files == nil and Enum.any?(bundle.apps, &uses_files?/1)}
            class="mt-1 block text-sm text-warn"
          >
            You haven't chosen a folder for your files, so it starts without them.
            <.link patch={~p"/welcome/files"} class="underline">Choose one</.link>
          </span>
        </span>
      </label>
      <div class="mt-2 flex flex-wrap items-center justify-between gap-3">
        <.link navigate={~p"/"} class="inline-flex min-h-[44px] items-center underline">
          Skip
        </.link>
        <.button :if={@bundles != []} type="submit" disabled={@chosen == []}>Install</.button>
      </div>
    </form>
    """
  end

  defp question(%{step: "finish"} = assigns) do
    ~H"""
    <.heading title={if @operations == %{}, do: "Your apps", else: "Installing your apps"}>
      <span :if={@operations != %{}}>
        This can take a few minutes. It goes on when you close this page.
      </span>
      <span :if={@operations == %{} and @apps == []}>There are none yet.</span>
    </.heading>
    <ul class="flex flex-col gap-3">
      <li :for={%{app: app, installed?: installed?} <- @apps} id={"welcome-#{app.id}"}>
        <.progress_of app={app} operation={@operations[app.id]} />
        <.failure
          :if={!@operations[app.id] && @errors[app.id]}
          title={"#{app.name} couldn't be installed"}
          error={@errors[app.id]}
        />
        <.button
          :if={!@operations[app.id] && @errors[app.id] && !installed?}
          type="button"
          class="mt-3"
          phx-click="retry"
          phx-value-id={app.id}
        >
          Try again
        </.button>
        <.ready
          :if={installed? && !@operations[app.id] && !@errors[app.id]}
          app={app}
          container={AppPage.main_container(@containers, app)}
          host={@host}
        />
      </li>
    </ul>
    <div class="mt-2 flex flex-wrap items-center justify-between gap-3">
      <.link patch={~p"/welcome/apps"} class="inline-flex min-h-[44px] items-center underline">
        Back
      </.link>
      <.link navigate={~p"/"} class={button_class("secondary")}>Go to the home screen</.link>
    </div>
    """
  end

  defp uses_files?(app), do: Enum.any?(app.folders, & &1.standard)

  attr :title, :string, required: true
  slot :inner_block, required: true

  defp heading(assigns) do
    ~H"""
    <div>
      <h1 class="text-[26px] font-semibold leading-tight">{@title}</h1>
      <p class="mt-1 max-w-[70ch] text-soft">{render_slot(@inner_block)}</p>
    </div>
    """
  end

  attr :address, :string, required: true
  attr :chosen, :any, required: true
  attr :name, :string, required: true
  slot :inner_block, required: true

  defp access(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="choose-access"
      phx-value-address={@address}
      aria-pressed={to_string(@address == @chosen)}
      class={[
        "card px-5 py-4 text-left hover:bg-ink/[.12]",
        @address == @chosen && "ring-2 ring-ink"
      ]}
    >
      <span class="block font-semibold">{@name}</span>
      <span class="block text-soft">{render_slot(@inner_block)}</span>
    </button>
    """
  end

  attr :to, :string, required: true
  attr :done, :boolean, required: true

  defp skip(assigns) do
    ~H"""
    <.link patch={@to} class="inline-flex min-h-[44px] items-center self-start underline">
      {if @done, do: "Continue", else: "Skip"}
    </.link>
    """
  end

  attr :app, Apps.App, required: true
  attr :operation, :any, required: true

  defp progress_of(assigns) do
    ~H"""
    <div :if={@operation}>
      <h2 class="mb-2 font-semibold">{@app.name}</h2>
      <.progress operation={@operation} />
    </div>
    """
  end

  attr :app, Apps.App, required: true
  attr :container, :any, required: true
  attr :host, :string, required: true

  defp ready(assigns) do
    assigns =
      assign(assigns,
        url: assigns.container && app_url(assigns.container, assigns.host),
        account?: Bundles.account?(assigns.app.id),
        login?: Apps.login(assigns.app) != nil
      )

    ~H"""
    <div class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4">
      <span class="h-[54px] w-[54px] flex-none">
        <span class="block origin-top-left scale-50">
          <.app_icon name={@app.name} image={@app.id} logo={@app.logo} />
        </span>
      </span>
      <div class="min-w-0 flex-[1_1_240px]">
        <h2 class="font-semibold">{@app.name} is installed</h2>
        <p :if={@account?} class="text-soft">
          Create your account now. Until you do, anyone who can open {@app.name} can become its
          administrator. It may need a minute to start.
        </p>
        <p :if={@login?} class="text-soft">
          Its username and password are on <.link navigate={~p"/manage/#{@app.id}"} class="underline">its page</.link>.
        </p>
        <p :if={@container && only_on_server?(@container, @host)} class="text-soft">
          It only opens on the server itself.
          <.link navigate={~p"/manage/#{@app.id}"} class="underline">Change this</.link>
        </p>
      </div>
      <a :if={@url} href={@url} target="_blank" rel="noopener" class={button_class("primary")}>
        {if @account?, do: "Create your account", else: "Open"}
      </a>
    </div>
    """
  end
end
