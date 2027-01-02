defmodule HomeyardWeb.AppSettings do
  @moduledoc """
  The port, variables, folders and graphics card of an app.

  The store asks for them when an app is installed, and Manage changes them after
  that. Both call `mount/1`, which also handles the events, and `load/3` for the app
  that is shown. Errors are put in the `errors` of the page, by the id of the app.
  """
  use HomeyardWeb, :html

  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias Homeyard.Apps
  alias Homeyard.Apps.Environment
  alias Homeyard.Folders
  alias Homeyard.Timezone
  alias Phoenix.LiveView.Socket

  @empty %{
    id: nil,
    app: nil,
    # The one in the store, when it isn't installed
    offered: nil,
    # As they are filled in
    port: "",
    env: %{},
    mounts: %{},
    # Whether the app could use a standard folder, if there were any
    ask_files?: false,
    gpu?: false,
    # Those of this machine, or nil while they aren't known
    gpus: nil,
    # The folder in the app that one is picked for
    picking: nil,
    # The folder in the app, and where its files will go
    moving: nil,
    old_volumes: %{}
  }

  @spec mount(Socket.t()) :: Socket.t()
  def mount(socket) do
    socket
    |> assign(:settings, @empty)
    |> attach_hook(:app_settings, :handle_event, &handle_event/3)
    |> attach_hook(:app_settings, :handle_info, &handle_info/2)
  end

  @doc """
  Starts with what an app has now, without the changes that weren't saved.

  The app is `nil` when it isn't installed. The store then also gives the one that it
  offers.
  """
  @spec load(Socket.t(), Apps.App.id() | nil, Apps.App.t() | nil, Apps.App.t() | nil) ::
          Socket.t()
  def load(socket, id, app, offered \\ nil)

  # Everything of an adopted app is in its own files
  def load(socket, id, %{source: :adopted}, _offered),
    do: assign(socket, :settings, %{@empty | id: id})

  def load(socket, id, app, offered) do
    socket
    |> assign(:settings, %{
      @empty
      | id: id,
        app: app,
        offered: if(app, do: nil, else: offered),
        port: (app && Apps.port(app)) || "",
        env: if(app, do: Apps.values(app), else: %{}),
        mounts: connected(id, app, offered),
        ask_files?: app == nil and ask_files?(offered),
        gpu?: app != nil and Apps.gpu?(app)
    })
    |> load_old_volumes()
    |> load_gpus(app || offered)
  end

  defp handle_event("set-gpu", params, socket),
    do: {:halt, put(socket, gpu?: params["gpu"] == "true")}

  defp handle_event("save-gpu", params, socket) do
    on? = params["gpu"] == "true"
    {:halt, socket |> put(gpu?: on?) |> run(&Apps.change_gpu(&1, on?))}
  end

  defp handle_event("set-port", %{"port" => port}, socket),
    do: {:halt, put(socket, port: port)}

  defp handle_event("save-port", %{"port" => port}, %{assigns: %{settings: settings}} = socket) do
    socket = put(socket, port: port)

    if settings.app,
      do: {:halt, run(socket, &Apps.change_port(&1, port))},
      else: {:halt, socket}
  end

  defp handle_event("set-env", %{"env" => env}, socket) when is_map(env),
    do: {:halt, put(socket, env: env)}

  defp handle_event("save-env", %{"env" => env}, socket) when is_map(env),
    do: {:halt, socket |> put(env: env) |> run(&Apps.change_values(&1, env))}

  defp handle_event("pick-folder", %{"target" => target}, socket),
    do: {:halt, put(socket, picking: target)}

  defp handle_event("close-picker", _params, socket),
    do: {:halt, put(socket, picking: nil)}

  defp handle_event("remove-folder", %{"target" => target}, socket),
    do: {:halt, put(socket, mounts: Map.delete(socket.assigns.settings.mounts, target))}

  defp handle_event("connect-folders", _params, socket),
    do: {:halt, run(socket, &Apps.connect_folders(&1, socket.assigns.settings.mounts))}

  defp handle_event("cancel-move", _params, socket), do: {:halt, put(socket, moving: nil)}

  defp handle_event("move-folder", _params, %{assigns: %{settings: settings}} = socket) do
    case settings.moving do
      {target, path} ->
        {:halt, socket |> put(moving: nil) |> run(&Apps.move_folder(&1, target, path))}

      # It was clicked twice
      nil ->
        {:halt, socket}
    end
  end

  defp handle_event("delete-old-volume", %{"target" => target}, socket),
    do: {:halt, socket |> run(&Apps.delete_old_volume(&1, target)) |> load_old_volumes()}

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  # The app's own files have to go along, which is only done after asking
  defp handle_info({:folder_picked, target, path}, %{assigns: %{settings: settings}} = socket) do
    if settings.app && Enum.any?(settings.app.folders, &(&1.path == target and &1.data)),
      do: {:halt, put(socket, picking: nil, moving: {target, path})},
      else: {:halt, put(socket, picking: nil, mounts: Map.put(settings.mounts, target, path))}
  end

  # What was picked already stays
  defp handle_info({:files_chosen, _path}, %{assigns: %{settings: settings}} = socket) do
    standard = if settings.offered, do: Apps.standard_folders(settings.offered), else: %{}
    {:halt, put(socket, ask_files?: false, mounts: Map.merge(standard, settings.mounts))}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp put(socket, changes), do: update(socket, :settings, &Map.merge(&1, Map.new(changes)))

  defp run(%{assigns: %{settings: %{id: id}}} = socket, change) do
    socket = update(socket, :errors, &Map.delete(&1, id))

    case change.(id) do
      :ok ->
        socket

      {:error, message} when is_binary(message) ->
        update(socket, :errors, &Map.put(&1, id, message))

      # It isn't there anymore, so the page has to look again
      {:error, _reason} ->
        send(self(), :catalog_changed)
        socket
    end
  end

  # Only for a page that is open, as Docker is asked for them
  defp load_old_volumes(%{assigns: %{settings: %{app: app}}} = socket) do
    volumes = if app && connected?(socket), do: Apps.old_volumes(app), else: %{}
    put(socket, old_volumes: volumes)
  end

  defp load_gpus(socket, %{gpu: gpu}) when gpu != nil do
    if connected?(socket), do: put(socket, gpus: Homeyard.Gpu.list()), else: socket
  end

  defp load_gpus(socket, _app), do: socket

  defp connected(nil, nil, _offered), do: %{}

  # Data that was kept is only of use with the files that belong to it
  defp connected(id, nil, offered) do
    kept = Map.filter(Apps.kept_folders(id), fn {_target, path} -> path end)
    if offered, do: Map.merge(Apps.standard_folders(offered), kept), else: kept
  end

  defp connected(_id, app, _offered), do: Apps.connected_folders(app)

  defp ask_files?(nil), do: false
  defp ask_files?(app), do: Enum.any?(app.folders, & &1.standard) and Folders.files() == nil

  attr :settings, :map, required: true

  def picker(assigns) do
    ~H"""
    <.live_component
      :if={@settings.picking}
      module={HomeyardWeb.StoreLive.FolderPicker}
      id="folder-picker"
      target={@settings.picking}
      path={@settings.mounts[@settings.picking]}
    />
    """
  end

  attr :app, Apps.App, required: true
  attr :installed, :any, required: true, doc: "the app as it is installed, or `nil`"
  attr :operation, :any, required: true
  attr :settings, :map, required: true
  attr :class, :string, default: "card px-5 py-4", doc: "of each section"

  def settings(assigns) do
    %{installed: installed, settings: settings} = assigns

    assigns =
      assign(assigns,
        mounts_changed: installed && settings.mounts != Apps.connected_folders(installed),
        kept_folders: if(installed, do: %{}, else: Apps.kept_folders(assigns.app.id))
      )

    ~H"""
    <section :if={(@installed || @app).host_network} id="port" class={@class}>
      <h2 class="font-semibold">Port {(@installed || @app).port}</h2>
      <p class="mt-1 max-w-[70ch] text-soft">
        {@app.name} uses the network of this machine directly, so its port can't be changed.
        Every device that can reach this machine can open it, whatever you chose for app access.
      </p>
    </section>
    <section
      :if={(@installed || @app).source != :compose && !(@installed || @app).host_network}
      id="port"
      class={["flex flex-wrap items-center gap-x-5 gap-y-3", @class]}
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
          value={@settings.port}
          placeholder={@app.port}
          maxlength="5"
          disabled={@operation != nil}
          class="min-h-[44px] w-[110px] rounded-xl border-ink/30 bg-field font-mono text-sm text-ink placeholder:text-soft"
        />
        <.button
          :if={@installed && !@operation && String.trim(@settings.port) != Apps.port(@installed)}
          type="submit"
        >
          Save and restart
        </.button>
      </form>
    </section>
    <.environment
      :if={(@installed || @app).source != :compose}
      app={@installed || @app}
      installed?={@installed != nil}
      env={@settings.env}
      class={@class}
      disabled={@operation != nil}
    />
    <section :if={(@installed || @app).folders != []} id="folders" class={@class}>
      <% folders = (@installed || @app).folders %>
      <h2 class="font-semibold">Folders</h2>
      <p :if={Enum.all?(folders, & &1.data)} class="mt-1 text-soft">
        Where {@app.name} keeps its files on this machine.
      </p>
      <p :if={!Enum.all?(folders, & &1.data)} class="mt-1 text-soft">
        Connect folders on this machine to the ones {@app.name} uses. Give apps that work together,
        such as one that downloads and one that sorts, the same folder.
      </p>
      <div
        :if={@settings.ask_files? && !@operation}
        class="my-3 rounded-xl border border-ink/20 px-4 py-3"
      >
        <.live_component module={HomeyardWeb.FilesFolder} id="files-folder" chosen={nil} />
      </div>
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
            !@settings.mounts[target] && "text-soft"
          ]}>
            {@settings.mounts[target] || if folder.data, do: "Kept by Docker", else: "Not connected"}
          </span>
          <span :if={!@operation} class="flex gap-2">
            <.button
              :if={@settings.mounts[target] && !(folder.data && @installed)}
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
                @settings.mounts[target] -> "Change"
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
              :if={path = !@operation && moving_to(@settings.moving, target)}
              id="confirm-move"
              class="my-2 rounded-xl border border-ink/20 px-4 py-3 text-base text-ink"
            >
              <p class="font-medium [overflow-wrap:anywhere]">
                Move the files of {@app.name} to {path}?
              </p>
              <p class="mt-1 text-soft">
                Homeyard copies them, so there must be enough space for both. {@app.name} is stopped in the
                meantime, which can take long for many files. The old ones stay in {@settings.mounts[
                  target
                ] ||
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
              :if={@settings.old_volumes[target] && !@operation}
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
                data-confirm={"Delete the old files in Docker? Check first that #{@app.name} has everything in #{@settings.mounts[target]}."}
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
    <.gpu
      :if={(@installed || @app).gpu}
      app={@installed || @app}
      installed?={@installed != nil}
      settings={@settings}
      class={@class}
      disabled={@operation != nil}
    />
    """
  end

  attr :app, Apps.App, required: true
  attr :installed?, :boolean, required: true
  attr :settings, :map, required: true
  attr :disabled, :boolean, required: true
  attr :class, :string, required: true

  defp gpu(assigns) do
    {ready, others} = Enum.split_with(assigns.settings.gpus || [], & &1.ready?)

    assigns =
      assign(assigns,
        known?: assigns.settings.gpus != nil,
        ready: ready,
        toolkit?: Enum.any?(others, &(&1.kind == :nvidia)),
        # Also when the card is gone, to turn it off
        on?: assigns.installed? && Apps.gpu?(assigns.app)
      )

    ~H"""
    <section id="gpu" class={@class}>
      <h2 class="font-semibold">Graphics card</h2>
      <p class="mt-1 max-w-[70ch] text-soft">{@app.gpu}</p>
      <form
        :if={@known? && (@ready != [] || @on?)}
        id="gpu-form"
        phx-change="set-gpu"
        phx-submit={if @installed?, do: "save-gpu", else: "set-gpu"}
        class="mt-2"
      >
        <%!-- For when the box isn't checked --%>
        <input type="hidden" name="gpu" value="false" />
        <label class="inline-flex min-h-[44px] items-center gap-3">
          <input
            type="checkbox"
            name="gpu"
            value="true"
            checked={@settings.gpu?}
            disabled={@disabled}
            class="h-5 w-5 rounded border-ink/30 bg-field text-accent"
          />
          <span :if={@ready != []}>
            Let {@app.name} use the graphics of {Enum.map_join(@ready, " and ", & &1.vendor)}
          </span>
          <span :if={@ready == []}>
            Let {@app.name} use it, when there is one. Homeyard can't find it now.
          </span>
        </label>
        <div :if={@installed? && !@disabled && @settings.gpu? != @on?}>
          <.button type="submit" class="mt-2">Save and restart {@app.name}</.button>
        </div>
      </form>
      <p :if={@known? && @ready == [] && !@on? && !@toolkit?} class="mt-1 max-w-[70ch]">
        Homeyard found no card of Intel, AMD or NVIDIA on this machine that apps can use.
      </p>
      <p :if={@toolkit?} class="mt-1 max-w-[70ch]">
        This machine has a card of NVIDIA. To use it, install the <a
          href="https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html"
          target="_blank"
          rel="noopener"
          class="underline"
        >NVIDIA Container Toolkit</a>, and set it up for Docker.
      </p>
    </section>
    """
  end

  attr :app, Apps.App, required: true
  attr :installed?, :boolean, required: true
  attr :env, :map, required: true
  attr :disabled, :boolean, required: true
  attr :class, :string, required: true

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
    <section :if={@any?} id="environment" class={@class}>
      <h2 class="font-semibold">Settings</h2>
      <p class="mt-1 max-w-[70ch] text-soft">
        The environment variables of {@app.name}. What you leave empty keeps its default.
        <span :if={@password? && !@installed?}>
          For the password, Homeyard then makes a strong one, which you can see here once it is installed.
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
          Managed by Homeyard ({length(@managed)})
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
      <select
        :if={@entry.variable == "APP_TIMEZONE"}
        id={"env-#{@entry.name}"}
        name={"env[#{@entry.name}]"}
        aria-describedby={env_help(@entry) && "env-help-#{@entry.name}"}
        class="min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink"
      >
        <option value="">Same as Homeyard ({Timezone.get()})</option>
        {Phoenix.HTML.Form.options_for_select(Timezone.options(@value), @value)}
      </select>
      <input
        :if={@entry.variable != "APP_TIMEZONE"}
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

  defp env_placeholder(%{variable: "APP_PASSWORD"}), do: "Made by Homeyard"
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

  defp moving_to({target, path}, target), do: path
  defp moving_to(_moving, _target), do: nil

  defp kept_message(nil),
    do: "Docker still has its files from before. With a folder, the app would start without them."

  defp kept_message(path),
    do: "Its files from before are in #{path}. Only pick another folder if you moved them there."

  attr :operation, :map, required: true

  @doc "How far something is that Homeyard does with an app."
  def progress(assigns) do
    ~H"""
    <div role="status" class="card px-5 py-4">
      <p class="font-medium">{HomeyardWeb.StoreLive.Index.progress_text(@operation)}</p>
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
  attr :title, :string, default: "Something went wrong"
  attr :class, :string, default: nil

  @doc "Why it failed."
  def failure(assigns) do
    ~H"""
    <div role="alert" class={["card px-5 py-4", @class]}>
      <p class="font-medium text-warn">{@title}</p>
      <p class="mt-1 whitespace-pre-line font-mono text-sm [overflow-wrap:anywhere]">{@error}</p>
    </div>
    """
  end
end
