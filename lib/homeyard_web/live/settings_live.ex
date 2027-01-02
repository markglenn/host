defmodule HomeyardWeb.SettingsLive do
  use HomeyardWeb, :live_view

  alias Homeyard.Alerts
  alias Homeyard.Alerts.Alert
  alias Homeyard.Apps
  alias Homeyard.Clock
  alias Homeyard.Docker.Client
  alias Homeyard.Folders
  alias Homeyard.Login
  alias Homeyard.Machine
  alias Homeyard.Themes
  alias Homeyard.Timezone
  alias Homeyard.Updates

  @sections [
    {"theme", "Theme", "hero-swatch"},
    {"clock", "Clock and timezone", "hero-clock"},
    {"folders", "Folders", "hero-folder"},
    {"https", "HTTPS", "hero-lock-closed"},
    {"apps", "App access", "hero-globe-alt"},
    {"alerts", "Alerts", "hero-bell"},
    {"login", "Login", "hero-key"},
    {"about", "About", "hero-information-circle"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Apps.subscribe()
      Alerts.subscribe()
      Homeyard.Https.subscribe()
    end

    {:ok, assign(socket, active_tab: :settings, sections: @sections)}
  end

  @impl true
  def handle_params(params, uri, socket) do
    case List.keyfind(@sections, params["section"] || "theme", 0) do
      {id, name, _icon} ->
        {:noreply,
         socket
         |> assign(section: id, page_title: "#{name} · Settings", error: nil, origin: origin(uri))
         |> assign(:passkey_origin, HomeyardWeb.Origin.for_passkeys(URI.parse(uri)))
         |> load(id)}

      nil ->
        {:noreply, push_patch(socket, to: ~p"/settings")}
    end
  end

  # Where this is opened, for the links in messages
  defp origin(uri), do: URI.to_string(%{URI.parse(uri) | path: nil, query: nil, fragment: nil})

  defp load(socket, "theme"), do: assign(socket, :themes, Themes.list())

  defp load(socket, "clock") do
    assign(socket,
      clock: Clock.format(),
      timezone: Timezone.chosen(),
      machine_timezone: Timezone.machine()
    )
  end

  defp load(socket, "folders"),
    do:
      assign(socket, places: Folders.places(), files: Folders.files(), browsing: false, place: "")

  defp load(socket, "apps") do
    assign(socket,
      access: Apps.access(),
      access_options: Apps.access_options(),
      others: Apps.list_other_access(),
      operations: Apps.list_operations()
    )
  end

  # Its component has everything
  defp load(socket, "https"), do: socket

  # The number gives an empty form after a change
  defp load(socket, "login"), do: assign(socket, :password_changes, 0)

  defp load(socket, "alerts") do
    channel = Alerts.channel()

    socket
    |> assign(
      channel: channel,
      # The one that is being filled in
      kind: (channel && channel.kind) || :off,
      # Nobody else may guess it, as that is enough to read the messages
      address: (channel && channel.url) || suggested_topic(),
      test: nil
    )
    |> load_alerts()
  end

  defp load(socket, "about") do
    docker =
      case Client.get_version() do
        {:ok, version} -> version
        {:error, _reason} -> "Can't be reached"
      end

    assign(socket,
      update: Updates.available(),
      update_check: nil,
      container?: Machine.container?(),
      facts: [
        {"Homeyard", to_string(Application.spec(:homeyard, :vsn))},
        {"Docker", docker},
        {"Runs",
         if(Machine.container?(), do: "In a container", else: "Directly on this machine")},
        {"License", "MIT"}
      ]
    )
  end

  defp load_alerts(socket),
    do: assign(socket, alerts: Alerts.list(), not_sent: Alerts.error())

  defp suggested_topic,
    do: "https://ntfy.sh/homeyard-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

  # Every page gets the new theme from `HomeyardWeb.Theme`, and so does this one
  @impl true
  def handle_event("choose-theme", %{"id" => id}, socket) do
    Themes.choose(id)
    {:noreply, load(socket, "theme")}
  end

  def handle_event("choose-clock", %{"id" => format}, socket) do
    Clock.put_format(format)
    {:noreply, load(socket, "clock")}
  end

  def handle_event("choose-timezone", %{"timezone" => name}, socket) do
    Timezone.put(name)
    {:noreply, load(socket, "clock")}
  end

  def handle_event("add-place", %{"path" => path}, socket) do
    case Folders.add_place(path) do
      {:ok, _path} -> {:noreply, socket |> assign(:error, nil) |> load("folders")}
      {:error, message} -> {:noreply, assign(socket, error: message, place: path)}
    end
  end

  def handle_event("type-place", %{"path" => path}, socket),
    do: {:noreply, assign(socket, :place, path)}

  def handle_event("browse-places", _params, socket),
    do: {:noreply, assign(socket, browsing: true, error: nil)}

  def handle_event("close-picker", _params, socket),
    do: {:noreply, assign(socket, :browsing, false)}

  def handle_event("remove-place", %{"path" => path}, socket) do
    Folders.remove_place(path)
    {:noreply, socket |> assign(:error, nil) |> load("folders")}
  end

  def handle_event("check-update", _params, socket) do
    {:noreply,
     socket
     |> assign(:update_check, :busy)
     |> start_async(:check_update, fn -> Updates.check() end)}
  end

  def handle_event("choose-access", %{"id" => address}, socket) do
    Apps.put_access(address)
    {:noreply, socket |> assign(:error, nil) |> load("apps")}
  end

  def handle_event("apply-access", _params, socket) do
    for app <- Apps.list_other_access(), do: Apps.apply_access(app.id)
    {:noreply, socket |> assign(:error, nil) |> load("apps")}
  end

  def handle_event("choose-alerts", %{"id" => "off"}, socket) do
    Alerts.put_channel(nil)
    {:noreply, socket |> assign(:error, nil) |> load("alerts")}
  end

  def handle_event("choose-alerts", %{"id" => id}, socket) when id in ["ntfy", "webhook"] do
    kind = if id == "ntfy", do: :ntfy, else: :webhook
    channel = socket.assigns.channel

    address =
      cond do
        channel && channel.kind == kind -> channel.url
        kind == :ntfy -> suggested_topic()
        true -> ""
      end

    {:noreply, assign(socket, kind: kind, address: address, error: nil, test: nil)}
  end

  # These names keep both out of the log
  def handle_event("save-alerts", %{"secret_url" => url, "token" => token}, socket) do
    channel = %Alerts.Channel{
      kind: socket.assigns.kind,
      url: url,
      token: token,
      page: socket.assigns.origin
    }

    case Alerts.put_channel(channel) do
      :ok -> {:noreply, socket |> assign(:error, nil) |> load("alerts") |> send_test()}
      {:error, message} -> {:noreply, assign(socket, error: message, address: url)}
    end
  end

  def handle_event(
        "change-password",
        %{"password" => current, "new_password" => new, "password_confirmation" => confirmation},
        socket
      ) do
    case Login.change_password(socket.assigns.login_id, current, new, confirmation) do
      :ok -> {:noreply, socket |> assign(:error, nil) |> update(:password_changes, &(&1 + 1))}
      {:error, message} -> {:noreply, assign(socket, :error, message)}
    end
  end

  def handle_event("test-alerts", _params, socket), do: {:noreply, send_test(socket)}

  defp send_test(socket),
    do: socket |> assign(:test, :busy) |> start_async(:test, &Alerts.test/0)

  @impl true
  def handle_async(:check_update, result, %{assigns: %{section: "about"}} = socket) do
    result = if result == {:ok, :ok}, do: :ok, else: :error
    {:noreply, assign(socket, update_check: result, update: Updates.available())}
  end

  # Another section was opened in the meantime
  def handle_async(:check_update, _result, socket), do: {:noreply, socket}

  def handle_async(:test, {:ok, result}, socket), do: {:noreply, assign(socket, :test, result)}

  def handle_async(:test, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, :test, {:error, "The log says what went wrong"})}

  @impl true
  def handle_info({:files_chosen, _path}, socket),
    do: {:noreply, socket |> assign(:error, nil) |> load("folders")}

  def handle_info({:place_picked, path}, socket),
    do: {:noreply, assign(socket, place: path, browsing: false, error: nil)}

  def handle_info(:https_changed, %{assigns: %{section: "https"}} = socket) do
    send_update(HomeyardWeb.HttpsSettings, id: "https")
    {:noreply, socket}
  end

  def handle_info(:alerts_changed, %{assigns: %{section: "alerts"}} = socket),
    do: {:noreply, load_alerts(socket)}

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
    <.intro title="Clock and timezone">How the home screen shows the time.</.intro>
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
    <form id="timezone-form" phx-change="choose-timezone" class="card mt-5 max-w-[640px] px-5 py-4">
      <label for="timezone" class="block font-semibold">Timezone for apps</label>
      <p id="timezone-help" class="mt-1 text-soft">
        New apps use this, and you can choose another one for each. Those that you already have
        keep theirs. The home screen has the time of your browser.
      </p>
      <select
        id="timezone"
        name="timezone"
        aria-describedby="timezone-help"
        class="mt-3 min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink"
      >
        <option value="">Same as this machine ({@machine_timezone})</option>
        {Phoenix.HTML.Form.options_for_select(Timezone.options(@timezone), @timezone)}
      </select>
    </form>
    """
  end

  defp section(%{id: "folders"} = assigns) do
    ~H"""
    <.intro title="Folders">
      Which folders on this machine your apps can use. An app only gets those that you connect to
      it.
    </.intro>
    <div class="card mb-6 max-w-[640px] px-5 py-4">
      <.live_component module={HomeyardWeb.FilesFolder} id="files-folder" chosen={@files} />
    </div>
    <h3 class="font-semibold">Places</h3>
    <p class="mb-3 mt-1 max-w-[70ch] text-soft">
      Where you can pick other folders. Only those that you add are offered.
    </p>
    <ul id="places" class="card max-w-[640px] divide-y divide-ink/10 px-5">
      <li :if={@places == []} class="py-4 text-soft">
        There are none yet. Add the folder or disk that has your files.
      </li>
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
        <span :if={!place.added} class="flex-none text-sm text-soft">
          Set when installing
        </span>
      </li>
    </ul>
    <form
      id={"add-place-#{length(@places)}"}
      phx-change="type-place"
      phx-submit="add-place"
      class="mt-4 flex max-w-[640px] flex-wrap gap-2"
    >
      <div class="relative min-w-0 flex-[1_1_220px]">
        <input
          type="text"
          name="path"
          value={@place}
          required
          placeholder="A place, such as /mnt/media"
          aria-label="Path of a place"
          autocomplete="off"
          autocapitalize="off"
          spellcheck="false"
          class="min-h-[44px] w-full rounded-xl border-ink/30 bg-ink/10 pr-14 text-ink placeholder:text-soft sm:pr-28"
        />
        <button
          type="button"
          phx-click="browse-places"
          aria-label="Browse"
          class="absolute inset-y-0 right-0 flex min-w-[44px] items-center justify-center gap-2 rounded-r-xl border-l border-ink/30 px-3 text-soft hover:bg-ink/10 hover:text-ink"
        >
          <.icon name="hero-folder-open-mini" class="flex-none" />
          <span class="hidden sm:inline">Browse</span>
        </button>
      </div>
      <.button type="submit">Add</.button>
    </form>
    <.live_component
      :if={@browsing}
      module={HomeyardWeb.StoreLive.FolderPicker}
      id="place-picker"
      places_only
      path={@place}
    />
    <p :if={@error} role="alert" class="mt-3 text-warn">{@error}</p>
    <p class="mt-4 max-w-[70ch] text-soft">
      Apps keep the folders they already have when you remove a place.
    </p>
    """
  end

  defp section(%{id: "apps"} = assigns) do
    ~H"""
    <.intro title="App access">
      Which devices can open the web pages of your apps. This doesn't change who can open Homeyard.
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
        New apps will use this. These have another choice: <span class="font-medium">{Enum.map_join(@others, ", ", & &1.name)}</span>.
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

  defp section(%{id: "https"} = assigns) do
    ~H"""
    <.intro title="HTTPS">
      Open Homeyard on a name of your own domain, with a certificate that every browser trusts. Your
      domain only leads to this machine in your own network, so nothing has to be open to the
      internet.
    </.intro>
    <.live_component module={HomeyardWeb.HttpsSettings} id="https" />
    """
  end

  defp section(%{id: "login"} = assigns) do
    ~H"""
    <.intro title="Login">
      This browser stays logged in, also when Homeyard restarts. It only has to log in again when you
      don't open Homeyard for 90 days.
    </.intro>
    <form
      id={"password-form-#{@password_changes}"}
      phx-submit="change-password"
      class="card flex max-w-[640px] flex-col gap-4 px-5 py-4"
    >
      <h3 class="text-lg font-semibold">Change the password</h3>
      <input type="text" name="username" value="admin" autocomplete="username" hidden />
      <div :for={
        {name, label, autocomplete} <- [
          {"password", "Current password", "current-password"},
          {"new_password", "New password", "new-password"},
          {"password_confirmation", "New password again", "new-password"}
        ]
      }>
        <label for={name} class="mb-1 block font-medium">{label}</label>
        <input
          type="password"
          id={name}
          name={name}
          required
          autocomplete={autocomplete}
          class="min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink"
        />
      </div>
      <p :if={@error} role="alert" class="text-warn">{@error}</p>
      <p :if={!@error && @password_changes > 0} role="status">
        The password is changed, and your other browsers are logged out. Passkeys still work, so
        remove those that you don't know.
      </p>
      <.button type="submit" class="self-start">Change password</.button>
    </form>
    <.live_component
      module={HomeyardWeb.PasskeySettings}
      id="passkey-settings"
      login_id={@login_id}
      origin={@passkey_origin}
    />
    <div class="mt-5 flex flex-wrap gap-x-6 gap-y-2">
      <.link href={~p"/login"} method="delete" class="inline-flex min-h-[44px] items-center underline">
        Log out
      </.link>
      <.link
        href={~p"/login?everywhere=true"}
        method="delete"
        class="inline-flex min-h-[44px] items-center underline"
      >
        Log out everywhere
      </.link>
    </div>
    """
  end

  defp section(%{id: "alerts"} = assigns) do
    ~H"""
    <.intro title="Alerts">
      A message when an app keeps crashing, stops with an error or fails its health check, and
      another when it works again. There is none when you stop or update an app yourself.
    </.intro>
    <div class="flex max-w-[640px] flex-col gap-3">
      <.choice
        :for={
          {id, name, text} <- [
            {:off, "No messages", "Problems are still listed below"},
            {:ntfy, "ntfy", "A notification on your phone or computer, with the free app ntfy"},
            {:webhook, "Webhook", "Sends JSON to an address, such as one of Home Assistant"}
          ]
        }
        event="choose-alerts"
        id={to_string(id)}
        chosen={id == @kind}
        name={name}
      >
        {text}
      </.choice>
    </div>

    <form
      :if={@kind != :off}
      id={"alerts-#{@kind}"}
      phx-submit="save-alerts"
      autocomplete="off"
      class="card mt-5 flex max-w-[640px] flex-col gap-4 px-5 py-4"
    >
      <div>
        <label for="alerts-url" class="mb-1 block font-medium">
          {if @kind == :ntfy, do: "Address of the topic", else: "Address"}
        </label>
        <input
          type="text"
          inputmode="url"
          id="alerts-url"
          name="secret_url"
          value={@address}
          required
          placeholder="https://"
          autocapitalize="off"
          spellcheck="false"
          class="min-h-[44px] w-full rounded-xl border-ink/30 bg-field font-mono text-sm text-ink placeholder:text-soft"
        />
        <p :if={@kind == :ntfy} class="mt-1 text-sm text-soft">
          Subscribe to this address in the ntfy app. Anyone who knows it can read the messages, so
          keep a name that is hard to guess. The messages go through ntfy.sh, unless you fill in a
          server of your own.
        </p>
      </div>
      <div>
        <label for="alerts-token" class="mb-1 block font-medium">
          Access token <span class="font-normal text-soft">(only if it needs one)</span>
        </label>
        <input
          type="password"
          id="alerts-token"
          name="token"
          placeholder={if @channel && @channel.token != "", do: "Saved", else: ""}
          autocomplete="new-password"
          class="min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink placeholder:text-soft"
        />
      </div>
      <p :if={@error} role="alert" class="text-warn">{@error}</p>
      <div class="flex flex-wrap items-center gap-x-4 gap-y-2">
        <.button type="submit" disabled={@test == :busy}>Save and send a test</.button>
        <.button
          :if={@channel && @channel.kind == @kind}
          type="button"
          variant="secondary"
          phx-click="test-alerts"
          disabled={@test == :busy}
        >
          Send a test
        </.button>
        <p role="status" class="min-w-0 [overflow-wrap:anywhere]">
          <%= case @test do %>
            <% nil -> %>
            <% :busy -> %>
              Sending…
            <% :ok -> %>
              <span class="text-ok">The test was sent</span>
            <% {:error, message} -> %>
              <span class="text-warn">The test failed. {message}.</span>
          <% end %>
        </p>
      </div>
    </form>
    <p :if={@not_sent && @test == nil} id="not-sent" class="mt-4 max-w-[640px] text-warn">
      The last message wasn't sent. {@not_sent}.
    </p>

    <h3 class="mb-2 mt-8 text-lg font-semibold">Last problems</h3>
    <ul id="alerts" class="card max-w-[640px] divide-y divide-ink/10 px-5">
      <li :if={@alerts == []} class="py-4 text-soft">
        There were none since Homeyard looks for them.
      </li>
      <li :for={alert <- @alerts} id={"alert-#{alert.id}"} class="py-3">
        <p class="flex flex-wrap justify-between gap-x-4">
          <span class="font-medium [overflow-wrap:anywhere]">{Alert.title(alert)}</span>
          <time
            id={"alert-time-#{alert.id}"}
            phx-hook="LocalTimeHook"
            phx-update="ignore"
            datetime={DateTime.to_iso8601(alert.started_at)}
            class="text-soft"
          >
            {Calendar.strftime(alert.started_at, "%Y-%m-%d %H:%M UTC")}
          </time>
        </p>
        <p class="text-sm text-soft">{Alert.text(alert)}</p>
        <p class="text-sm">
          <%= cond do %>
            <% alert.ended_at == nil -> %>
              <span class="text-warn">Not solved yet</span>
            <% alert.works -> %>
              <span class="text-ok">Works again after {Alert.duration(alert)}</span>
            <% true -> %>
              <span class="text-soft">Stopped or removed after {Alert.duration(alert)}</span>
          <% end %>
        </p>
      </li>
    </ul>
    """
  end

  defp section(%{id: "about"} = assigns) do
    ~H"""
    <.intro title="About">A dashboard for the containers on your own server.</.intro>
    <HomeyardWeb.Logo.logo class="mb-6 h-14 w-auto self-start" />
    <section :if={@update} id="update" class="card mb-5 max-w-[640px] px-5 py-4">
      <h3 class="font-semibold text-warn">Homeyard {@update.version} is available</h3>
      <p class="mt-1">
        {if @container?,
          do: "To update, run this on the server, in the folder with your compose.yaml:",
          else: "To update, run this on the server:"}
      </p>
      <pre class="mt-3 overflow-x-auto rounded-xl bg-ink/10 px-4 py-3 font-mono text-sm">{update_command(@container?)}</pre>
      <p class="mt-3 flex flex-wrap gap-x-5">
        <a
          href={@update.url}
          target="_blank"
          rel="noopener"
          class="inline-flex min-h-[44px] items-center underline"
        >
          What's new
        </a>
        <a
          href="https://github.com/homeyardapp/homeyard#update-homeyard"
          target="_blank"
          rel="noopener"
          class="inline-flex min-h-[44px] items-center underline"
        >
          More about updating
        </a>
      </p>
    </section>
    <dl class="card max-w-[640px] divide-y divide-ink/10 px-5">
      <div :for={{name, value} <- @facts} class="flex min-h-[52px] items-center justify-between gap-4">
        <dt class="text-soft">{name}</dt>
        <dd class="text-right font-medium">{value}</dd>
      </div>
    </dl>
    <a
      href="https://github.com/homeyardapp/homeyard"
      target="_blank"
      rel="noopener"
      class="mt-4 inline-flex min-h-[44px] items-center underline"
    >
      Source code
    </a>
    <p id="update-check" class="text-soft">
      <span role="status">{update_text(@update_check, @update)}</span>
      <button
        :if={@update_check != :busy}
        type="button"
        phx-click="check-update"
        class="min-h-[44px] font-medium underline"
      >
        Check for updates
      </button>
    </p>
    """
  end

  defp update_text(:busy, _update), do: "Looking for a newer version…"
  defp update_text(:error, _update), do: "GitHub couldn't be reached."
  defp update_text(:ok, nil), do: "You have the newest version."
  defp update_text(_result, _update), do: nil

  defp update_command(true),
    do: "sudo docker compose pull\nsudo docker compose up --detach"

  defp update_command(false) do
    "curl -fsSLO https://raw.githubusercontent.com/homeyardapp/homeyard/main/install.sh\n" <>
      "sudo sh install.sh"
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
      style={HomeyardWeb.Theme.variables(@theme)}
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
