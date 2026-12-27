defmodule HostWeb.SettingsLive do
  use HostWeb, :live_view

  alias Host.Apps
  alias Host.Clock
  alias Host.Docker.Client
  alias Host.Folders
  alias Host.Machine
  alias Host.Themes

  @sections [
    {"theme", "Theme", "hero-swatch"},
    {"clock", "Clock", "hero-clock"},
    {"folders", "Folders", "hero-folder"},
    {"apps", "App access", "hero-globe-alt"},
    {"about", "About", "hero-information-circle"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Apps.subscribe()
    {:ok, assign(socket, active_tab: :settings, sections: @sections)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case List.keyfind(@sections, params["section"] || "theme", 0) do
      {id, name, _icon} ->
        {:noreply,
         socket
         |> assign(section: id, page_title: "#{name} · Settings", error: nil)
         |> load(id)}

      nil ->
        {:noreply, push_patch(socket, to: ~p"/settings")}
    end
  end

  defp load(socket, "theme"), do: assign(socket, :themes, Themes.list())
  defp load(socket, "clock"), do: assign(socket, :clock, Clock.format())
  defp load(socket, "folders"), do: assign(socket, :places, Folders.places())

  defp load(socket, "apps") do
    assign(socket,
      access: Apps.access(),
      access_options: Apps.access_options(),
      others: Apps.list_other_access(),
      operations: Apps.list_operations()
    )
  end

  defp load(socket, "about") do
    docker =
      case Client.get_version() do
        {:ok, version} -> version
        {:error, _reason} -> "Can't be reached"
      end

    assign(socket,
      facts: [
        {"Host", to_string(Application.spec(:host, :vsn))},
        {"Docker", docker},
        {"Runs",
         if(Machine.container?(), do: "In a container", else: "Directly on this machine")},
        {"License", "MIT"}
      ]
    )
  end

  # Every page gets the new theme from `HostWeb.Theme`, and so does this one
  @impl true
  def handle_event("choose-theme", %{"id" => id}, socket) do
    Themes.choose(id)
    {:noreply, load(socket, "theme")}
  end

  def handle_event("choose-clock", %{"id" => format}, socket) do
    Clock.put_format(format)
    {:noreply, load(socket, "clock")}
  end

  def handle_event("add-place", %{"path" => path}, socket) do
    case Folders.add_place(path) do
      :ok -> {:noreply, socket |> assign(:error, nil) |> load("folders")}
      {:error, message} -> {:noreply, assign(socket, :error, message)}
    end
  end

  def handle_event("remove-place", %{"path" => path}, socket) do
    Folders.remove_place(path)
    {:noreply, socket |> assign(:error, nil) |> load("folders")}
  end

  def handle_event("choose-access", %{"id" => address}, socket) do
    Apps.put_access(address)
    {:noreply, socket |> assign(:error, nil) |> load("apps")}
  end

  def handle_event("apply-access", _params, socket) do
    for app <- Apps.list_other_access(), do: Apps.apply_access(app.id)
    {:noreply, socket |> assign(:error, nil) |> load("apps")}
  end

  @impl true
  def handle_info({:app_finished, id, :access, {:error, message}}, socket),
    do: {:noreply, socket |> assign(:error, "#{id}: #{message}") |> reload_apps()}

  def handle_info({:app_finished, _id, _action, _result}, socket),
    do: {:noreply, reload_apps(socket)}

  def handle_info(_message, socket), do: {:noreply, socket}

  defp reload_apps(%{assigns: %{section: "apps"}} = socket), do: load(socket, "apps")
  defp reload_apps(socket), do: socket

  @impl true
  def render(assigns) do
    ~H"""
    <main class="panel flex w-full max-w-[1296px] flex-col gap-5 px-5 py-6 sm:px-7 md:min-h-[560px]">
      <h1 class="text-[30px] font-semibold leading-tight tracking-[-0.01em]">Settings</h1>
      <div class="flex min-w-0 flex-col gap-x-8 gap-y-6 md:flex-row">
        <nav aria-label="Settings" class="flex flex-wrap gap-1 md:w-[200px] md:flex-none md:flex-col">
          <.link
            :for={{id, name, icon} <- @sections}
            patch={~p"/settings/#{id}"}
            aria-current={id == @section && "page"}
            class={[
              "flex min-h-[44px] items-center gap-3 rounded-xl px-3 font-medium",
              if(id == @section, do: "bg-ink/20", else: "hover:bg-ink/10")
            ]}
          >
            <.icon name={icon} class="hidden h-5 w-5 flex-none md:block" /> {name}
          </.link>
        </nav>
        <div class="min-w-0 flex-1">
          <.section id={@section} {assigns} />
        </div>
      </div>
    </main>
    """
  end

  attr :title, :string, required: true
  slot :inner_block, required: true

  defp intro(assigns) do
    ~H"""
    <h2 class="text-xl font-semibold">{@title}</h2>
    <p class="mb-5 mt-1 max-w-[70ch] text-soft">{render_slot(@inner_block)}</p>
    """
  end

  defp section(%{id: "theme"} = assigns) do
    ~H"""
    <.intro title="Theme">The colors and wallpaper of every page, on all your devices.</.intro>
    <div class="grid grid-cols-[repeat(auto-fill,minmax(min(300px,100%),1fr))] gap-4">
      <button
        :for={theme <- @themes}
        id={"theme-#{theme.id}"}
        type="button"
        phx-click="choose-theme"
        phx-value-id={theme.id}
        aria-pressed={to_string(theme.id == @theme.id)}
        class={[
          "card overflow-hidden text-left hover:bg-ink/[.12]",
          theme.id == @theme.id && "ring-2 ring-ink"
        ]}
      >
        <.preview theme={theme} />
        <span class="flex items-center justify-between gap-3 px-5 py-4">
          <span class="min-w-0">
            <span class="block text-lg font-semibold">{theme.name}</span>
            <span class="block text-soft">{theme.tagline}</span>
          </span>
          <span :if={theme.id == @theme.id} class="flex flex-none items-center gap-1 font-medium">
            <.icon name="hero-check-mini" /> In use
          </span>
        </span>
      </button>
    </div>
    """
  end

  defp section(%{id: "clock"} = assigns) do
    ~H"""
    <.intro title="Clock">How the home screen shows the time.</.intro>
    <div class="flex max-w-[640px] flex-col gap-3">
      <.choice
        :for={
          {id, name, text} <- [
            {"auto", "Automatic", "As usual for the language of your browser"},
            {"12", "12 hours", "Such as 8:30 in the evening"},
            {"24", "24 hours", "Such as 20:30 in the evening"}
          ]
        }
        event="choose-clock"
        id={id}
        chosen={id == @clock}
        name={name}
      >
        {text}
      </.choice>
    </div>
    """
  end

  defp section(%{id: "folders"} = assigns) do
    ~H"""
    <.intro title="Folders">
      The places on this machine where you can pick folders for your apps. An app only gets the
      folders that you connect to it in the store.
    </.intro>
    <ul id="places" class="card max-w-[640px] divide-y divide-ink/10 px-5">
      <li :if={@places == []} class="py-4 text-soft">There are none yet.</li>
      <li :for={place <- @places} class="flex min-h-[60px] items-center justify-between gap-4 py-2">
        <span class="min-w-0">
          <span class="block font-mono text-sm [overflow-wrap:anywhere]">{place.path}</span>
          <span :if={!place.found} class="block text-sm text-warn">Not found</span>
        </span>
        <.button
          :if={place.added}
          type="button"
          variant="secondary"
          phx-click="remove-place"
          phx-value-path={place.path}
          aria-label={"Remove #{place.path}"}
        >
          Remove
        </.button>
        <span :if={!place.added} class="flex-none text-sm text-soft">Always there</span>
      </li>
    </ul>
    <form
      id={"add-place-#{length(@places)}"}
      phx-submit="add-place"
      class="mt-4 flex max-w-[640px] flex-wrap gap-2"
    >
      <input
        type="text"
        name="path"
        required
        placeholder="Another place, such as /volume1"
        aria-label="Path of another place"
        autocomplete="off"
        autocapitalize="off"
        spellcheck="false"
        class="min-h-[44px] min-w-0 flex-[1_1_220px] rounded-xl border-ink/30 bg-ink/10 text-ink placeholder:text-soft"
      />
      <.button type="submit">Add</.button>
    </form>
    <p :if={@error} role="alert" class="mt-3 text-warn">{@error}</p>
    <p class="mt-4 max-w-[70ch] text-soft">
      Apps keep the folders they already have when you remove a place.
    </p>
    """
  end

  defp section(%{id: "apps"} = assigns) do
    ~H"""
    <.intro title="App access">
      Which devices can open the web pages of your apps. This doesn't change who can open Host.
    </.intro>
    <div class="flex max-w-[640px] flex-col gap-3">
      <.choice
        :for={address <- @access_options}
        event="choose-access"
        id={address}
        chosen={address == @access}
        name={access_name(address)}
      >
        {access_text(address)}
      </.choice>
    </div>
    <div :if={@others != []} id="other-access" class="card mt-5 max-w-[640px] px-5 py-4">
      <p>
        New apps will use this. These still have what was chosen before: <span class="font-medium">{Enum.map_join(@others, ", ", & &1.name)}</span>.
      </p>
      <.button
        type="button"
        class="mt-3"
        phx-click="apply-access"
        disabled={Enum.all?(@others, &is_map_key(@operations, &1.id))}
      >
        {if Enum.any?(@others, &is_map_key(@operations, &1.id)),
          do: "Restarting…",
          else: "Change and restart them"}
      </.button>
    </div>
    <p :if={@error} role="alert" class="mt-4 max-w-[640px] text-warn [overflow-wrap:anywhere]">
      {@error}
    </p>
    """
  end

  defp section(%{id: "about"} = assigns) do
    ~H"""
    <.intro title="About">A dashboard for the containers on your own server.</.intro>
    <HostWeb.Logo.logo class="mb-6 h-14 w-auto self-start" />
    <dl class="card max-w-[640px] divide-y divide-ink/10 px-5">
      <div :for={{name, value} <- @facts} class="flex min-h-[52px] items-center justify-between gap-4">
        <dt class="text-soft">{name}</dt>
        <dd class="text-right font-medium">{value}</dd>
      </div>
    </dl>
    <a
      href="https://github.com/markglenn/host"
      target="_blank"
      rel="noopener"
      class="mt-4 inline-flex min-h-[44px] items-center underline"
    >
      Source code
    </a>
    """
  end

  defp access_name("127.0.0.1"), do: "Only this machine"
  defp access_name("0.0.0.0"), do: "Every device on your network"
  defp access_name(address), do: "Only through #{address}"

  defp access_text("127.0.0.1"), do: "The safest. Other devices need a tunnel or a proxy."

  defp access_text("0.0.0.0"),
    do:
      "Anyone on the network can open them. Some apps let the first visitor create the account, " <>
        "so set up a new app right away."

  defp access_text(_address), do: "The address that this machine was set up with."

  attr :event, :string, required: true
  attr :id, :string, required: true
  attr :chosen, :boolean, required: true
  attr :name, :string, required: true
  slot :inner_block, required: true

  defp choice(assigns) do
    ~H"""
    <button
      type="button"
      phx-click={@event}
      phx-value-id={@id}
      aria-pressed={to_string(@chosen)}
      class={[
        "card flex items-center justify-between gap-4 px-5 py-4 text-left hover:bg-ink/[.12]",
        @chosen && "ring-2 ring-ink"
      ]}
    >
      <span class="min-w-0">
        <span class="block font-semibold">{@name}</span>
        <span class="block text-soft">{render_slot(@inner_block)}</span>
      </span>
      <.icon :if={@chosen} name="hero-check-mini" class="flex-none" />
    </button>
    """
  end

  attr :theme, Themes.Theme, required: true

  defp preview(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      style={HostWeb.Theme.variables(@theme)}
      class="theme-preview flex h-[190px] items-start justify-between gap-4 p-5"
    >
      <span>
        <span class="block text-[40px] font-light leading-none tracking-[-0.03em]">9:41</span>
        <span class="mt-1.5 block text-xs text-label">{@theme.name}</span>
        <span class="mt-4 inline-flex rounded-xl bg-accent px-3 py-1.5 text-xs font-medium text-on-accent">
          Open
        </span>
      </span>
      <span class="glass w-[130px] p-4 text-xs">
        <span class="block text-label">Storage</span>
        <span class="mt-2 block h-2 overflow-hidden rounded-full bg-ink/20">
          <span class="block h-full w-2/3 bg-graph-2" />
        </span>
        <span class="mt-3 flex h-7 items-end gap-1">
          <span
            :for={height <- [40, 65, 50, 90, 70, 100]}
            class="flex-1 bg-graph-1"
            style={"height: #{height}%"}
          />
        </span>
      </span>
    </span>
    """
  end
end
