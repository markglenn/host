defmodule HomeyardWeb.StoreLive.Compose do
  @moduledoc """
  Installs an app from a Compose file that the user pastes or has a link to, or
  changes one that was installed like that.

  The file is checked first, to show what it does and to ask for its variables.
  Changing anything means that it has to be checked again.
  """
  use HomeyardWeb, :live_view

  alias Homeyard.Apps
  alias Homeyard.Apps.ComposeFile
  alias Homeyard.Apps.ComposeLink

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket), do: Apps.subscribe()

    socket =
      assign(socket,
        active_tab: :store,
        page_title: "Add an app",
        # The installed app that is changed
        app: nil,
        link: "",
        link_error: nil,
        fetching: false,
        fetched: false,
        form: %{"name" => "", "logo" => "", "text" => "", "env_variables" => ""},
        # What was filled in, also for variables that the file doesn't use anymore
        values: Apps.suggested_variables(),
        variables: [],
        # Those that were picked instead of the ones in the file
        folders: %{},
        ports: %{},
        picking: nil,
        backup: true,
        review: nil,
        error: nil,
        installing: nil,
        operation: nil
      )

    if socket.assigns.live_action == :edit,
      do: {:ok, load_app(socket, params["id"])},
      else: {:ok, socket}
  end

  defp load_app(socket, id) do
    case Apps.compose_source(id) do
      {:ok, app, text, variables} ->
        operation = Apps.list_operations()[id]

        socket =
          assign(socket,
            active_tab: :manage,
            app: app,
            page_title: "Edit #{app.name}",
            form: %{
              "name" => app.name,
              "logo" => app.logo || "",
              "text" => text,
              "env_variables" => ""
            },
            values: Map.merge(socket.assigns.values, variables),
            folders: app.chosen_folders,
            ports: app.chosen_ports,
            installing: operation && id,
            operation: operation
          )

        if connected?(socket), do: load_review(socket, variables), else: socket

      {:error, :not_found} ->
        push_navigate(socket, to: ~p"/store")
    end
  end

  defp load_review(socket, variables) do
    socket = check(socket, %{attrs(socket.assigns) | variables: variables})
    used = Enum.map(socket.assigns.variables, & &1.name)

    # The others can be for a service that gets everything in the .env file
    others =
      Map.reject(variables, fn {name, value} ->
        name in used or Apps.suggested_variables()[name] == value
      end)

    form = %{socket.assigns.form | "env_variables" => ComposeFile.format_variables(others)}
    assign(socket, :form, form)
  end

  defp check(socket, attrs) do
    case Apps.check_compose(attrs) do
      {:ok, review, variables} ->
        assign(socket, review: review, variables: variables, error: nil)

      {:error, message, variables} ->
        assign(socket, review: nil, variables: variables, error: message)
    end
  end

  @impl true
  def handle_event("change", params, socket), do: {:noreply, change(socket, params)}

  def handle_event("fetch", %{"link" => link}, %{assigns: %{fetching: false}} = socket) do
    {:noreply,
     socket
     |> assign(link: link, link_error: nil, fetching: true, fetched: false)
     |> start_async(:fetch, fn -> ComposeLink.fetch(link) end)}
  end

  # It was clicked twice
  def handle_event("fetch", _params, socket), do: {:noreply, socket}

  def handle_event("check", params, socket) do
    socket = change(socket, params)
    {:noreply, check(socket, attrs(socket.assigns))}
  end

  def handle_event("install", _params, %{assigns: %{review: review}} = socket)
      when review != nil do
    attrs = attrs(socket.assigns)

    result =
      if attrs.id,
        do:
          with(
            :ok <- Apps.edit_compose(attrs, backup: socket.assigns.backup),
            do: {:ok, attrs.id}
          ),
        else: Apps.install_compose(attrs)

    case result do
      {:ok, id} -> {:noreply, assign(socket, installing: id, error: nil)}
      {:error, message} -> {:noreply, assign(socket, review: nil, error: message)}
    end
  end

  def handle_event("install", _params, socket), do: {:noreply, socket}

  def handle_event("set-backup", params, socket),
    do: {:noreply, assign(socket, :backup, params["backup"] == "true")}

  def handle_event("pick-folder", %{"key" => key}, %{assigns: %{review: review}} = socket)
      when review != nil do
    place = Enum.find(review.folders ++ review.volumes, &(&1.key == key and &1.changeable))
    {:noreply, assign(socket, :picking, place)}
  end

  def handle_event("pick-folder", _params, socket), do: {:noreply, socket}
  def handle_event("close-picker", _params, socket), do: {:noreply, assign(socket, :picking, nil)}

  def handle_event("reset-folder", %{"key" => key}, socket),
    do: {:noreply, choose(socket, folders: Map.delete(socket.assigns.folders, key))}

  def handle_event("set-ports", %{"ports" => ports}, %{assigns: %{review: review}} = socket)
      when review != nil do
    originals = Map.new(review.ports, &{&1.key, &1.original})

    ports =
      Map.reject(Map.merge(socket.assigns.ports, ports), fn {key, port} ->
        String.trim(port) in ["", originals[key]]
      end)

    {:noreply, if(ports == socket.assigns.ports, do: socket, else: choose(socket, ports: ports))}
  end

  def handle_event("set-ports", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:fetch, {:ok, {:ok, file}}, %{assigns: %{installing: nil}} = socket) do
    name = socket.assigns.form["name"]
    name = if String.trim(name) == "", do: file.name, else: name

    # What was picked is for the folders and ports of another file
    socket =
      socket
      |> assign(fetching: false, fetched: true, folders: %{}, ports: %{})
      |> change(%{"text" => file.text, "name" => name})

    {:noreply, if(name == "", do: socket, else: check(socket, attrs(socket.assigns)))}
  end

  def handle_async(:fetch, {:ok, {:error, message}}, socket),
    do: {:noreply, assign(socket, fetching: false, link_error: message)}

  def handle_async(:fetch, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, fetching: false, link_error: "The file couldn't be downloaded")}

  # The app is already being installed
  def handle_async(:fetch, _result, socket), do: {:noreply, assign(socket, :fetching, false)}

  @impl true
  def handle_info({:folder_picked, key, path}, socket) do
    socket = assign(socket, :picking, nil)
    {:noreply, choose(socket, folders: Map.put(socket.assigns.folders, key, path))}
  end

  def handle_info({:app_progress, id, progress}, %{assigns: %{installing: id}} = socket),
    do: {:noreply, assign(socket, :operation, progress)}

  def handle_info({:app_finished, id, action, result}, %{assigns: %{installing: id}} = socket) do
    case result do
      :ok when action in [:install, :edit] ->
        {:noreply, push_navigate(socket, to: ~p"/manage/#{id}")}

      # Something from another page
      :ok ->
        {:noreply, load_app(socket, id)}

      {:error, message} ->
        {:noreply, assign(socket, installing: nil, operation: nil, review: nil, error: message)}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  # Another folder or port can have other warnings, so it is checked again
  defp choose(%{assigns: %{review: review, installing: nil}} = socket, choice)
       when review != nil do
    changed = assign(socket, choice)

    case Apps.check_compose(attrs(changed.assigns)) do
      {:ok, review, variables} ->
        assign(changed, review: review, variables: variables, error: nil)

      {:error, message, _variables} ->
        assign(socket, review: nil, error: message)
    end
  end

  defp choose(socket, _choice), do: socket

  defp change(socket, params) do
    %{form: form, values: values} = socket.assigns
    new = Map.merge(form, Map.take(params, Map.keys(form)))
    values = Map.merge(values, params["variables"] || %{})

    # Pasting an .env file fills in the fields
    values =
      if new["env_variables"] == form["env_variables"],
        do: values,
        else: Map.merge(values, ComposeFile.parse_variables(new["env_variables"]))

    if new == form and values == socket.assigns.values,
      do: socket,
      else: assign(socket, form: new, values: values, review: nil, error: nil)
  end

  defp attrs(%{form: form, values: values, variables: variables} = assigns) do
    # A service can use everything that is in the .env file
    names =
      Map.keys(ComposeFile.parse_variables(form["env_variables"])) ++
        Enum.map(variables, & &1.name) ++ Map.keys(Apps.suggested_variables())

    # An empty one would replace the default of the file
    values =
      for {name, value} <- Map.take(values, names), value != "", into: %{}, do: {name, value}

    %{
      name: form["name"],
      logo: form["logo"],
      text: form["text"],
      variables: values,
      folders: assigns.folders,
      ports: assigns.ports,
      id: assigns.app && assigns.app.id
    }
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main class="panel flex w-full max-w-[900px] flex-col gap-5 px-5 py-6 sm:px-7">
      <.link
        navigate={if @app, do: ~p"/manage/#{@app.id}", else: ~p"/store"}
        class="inline-flex min-h-[44px] items-center gap-1 self-start text-soft"
      >
        <.icon name="hero-chevron-left-mini" /> {if @app, do: @app.name, else: "Store"}
      </.link>
      <div>
        <h1 class="text-[30px] font-semibold leading-tight tracking-[-0.01em]">{@page_title}</h1>
        <p :if={@app} class="mt-1 max-w-[70ch] text-soft">
          Saving downloads the newest images and restarts {@app.name}. Homeyard makes a backup first, and
          goes back to it if the app doesn't start. Picking another folder doesn't move the data that is already there.
        </p>
        <p :if={!@app} class="mt-1 max-w-[70ch] text-soft">
          Many projects have a Compose file in their instructions. Use a link to it or paste it, and
          Homeyard shows what it does before it installs anything.
        </p>
      </div>

      <form :if={!@app && !@installing} id="link-form" phx-submit="fetch" autocomplete="off">
        <.field
          id="compose-link"
          label="Link to a Compose file (optional)"
          help="The page of the file on GitHub works too, and often that of the project."
        >
          <div class="flex flex-wrap gap-2">
            <input
              type="text"
              id="compose-link"
              name="link"
              value={@link}
              placeholder="https://"
              inputmode="url"
              spellcheck="false"
              autocapitalize="off"
              required
              class={[input_class(), "min-w-0 flex-[1_1_300px]"]}
            />
            <.button type="submit" variant="secondary" disabled={@fetching}>
              {if @fetching, do: "Getting it…", else: "Get the file"}
            </.button>
          </div>
        </.field>
        <p :if={@link_error} role="alert" class="mt-2 text-warn [overflow-wrap:anywhere]">
          {@link_error}
        </p>
        <p :if={@fetched} role="status" class="mt-2">
          Homeyard has the file. Below it, you can see what it does or still needs.
        </p>
      </form>

      <form
        id="compose-form"
        phx-change="change"
        phx-submit="check"
        autocomplete="off"
        class="flex flex-col gap-4"
      >
        <fieldset disabled={@installing != nil} class="contents">
          <div class="grid gap-4 sm:grid-cols-2">
            <.field id="compose-name" label="Name">
              <input
                type="text"
                id="compose-name"
                name="name"
                value={@form["name"]}
                maxlength="60"
                class={input_class()}
              />
            </.field>
            <.field id="compose-logo" label="Address of an icon (optional)">
              <input
                type="text"
                id="compose-logo"
                name="logo"
                value={@form["logo"]}
                placeholder="https://"
                inputmode="url"
                class={input_class()}
              />
            </.field>
          </div>
          <.field id="compose-text" label="Compose file">
            <textarea
              id="compose-text"
              name="text"
              rows="14"
              phx-debounce="300"
              spellcheck="false"
              autocapitalize="off"
              placeholder="services:"
              class={[input_class(), "whitespace-pre font-mono text-sm"]}
            >{Phoenix.HTML.Form.normalize_value("textarea", @form["text"])}</textarea>
          </.field>
          <.field
            id="compose-env"
            label="Variables from an .env file (optional)"
            help="Only if the project comes with one. Homeyard asks for the ones that the Compose file uses."
          >
            <textarea
              id="compose-env"
              name="env_variables"
              rows="3"
              phx-debounce="300"
              spellcheck="false"
              autocapitalize="off"
              placeholder="NAME=value"
              class={[input_class(), "whitespace-pre font-mono text-sm"]}
            >{Phoenix.HTML.Form.normalize_value("textarea", @form["env_variables"])}</textarea>
          </.field>

          <section :if={@variables != []} id="variables" class="card px-5 py-4">
            <h2 class="font-semibold">Variables</h2>
            <p class="mt-1 text-soft">The Compose file uses these. Pick your own passwords.</p>
            <div class="mt-3 grid gap-4 sm:grid-cols-2">
              <.field
                :for={variable <- @variables}
                id={"variable-#{variable.name}"}
                label={variable.name}
                help={variable_help(variable, @values[variable.name] || "")}
              >
                <input
                  type="text"
                  id={"variable-#{variable.name}"}
                  name={"variables[#{variable.name}]"}
                  value={@values[variable.name]}
                  placeholder={variable.default}
                  spellcheck="false"
                  autocapitalize="off"
                  class={[input_class(), "font-mono text-sm"]}
                />
              </.field>
            </div>
          </section>
        </fieldset>

        <div :if={@error} role="alert" class="card px-5 py-4">
          <p class="font-medium text-warn">
            {if @app, do: "This isn't saved", else: "This can't be installed yet"}
          </p>
          <p class="mt-1 whitespace-pre-line [overflow-wrap:anywhere]">{@error}</p>
        </div>

        <.button :if={!@review} type="submit" class="self-start" phx-disable-with="Checking…">
          Check
        </.button>
      </form>

      <.review :if={@review} review={@review} disabled={@installing != nil} />

      <.live_component
        :if={@picking}
        module={HomeyardWeb.StoreLive.FolderPicker}
        id="folder-picker"
        target={@picking.key}
        label={String.replace_prefix(@picking.key, "volume:", "")}
        path={@picking.chosen || start_path(@picking)}
      />

      <div :if={@operation} role="status" class="card px-5 py-4">
        <p class="font-medium">{HomeyardWeb.StoreLive.Index.progress_text(@operation)}</p>
        <div class="mt-3 h-2 overflow-hidden rounded-full bg-ink/20">
          <div
            class={["h-full rounded-full bg-ok", !@operation.percent && "animate-pulse"]}
            style={"width: #{@operation.percent || 100}%"}
          />
        </div>
      </div>

      <form :if={@app && @review && !@installing} id="backup-form" phx-change="set-backup">
        <label class="flex min-h-[44px] items-center gap-3 font-medium">
          <input type="hidden" name="backup" value="false" />
          <input
            type="checkbox"
            name="backup"
            value="true"
            checked={@backup}
            class="h-5 w-5 rounded border-ink/30 bg-field text-accent"
          /> Back up {@app.name} first
        </label>
        <p class="max-w-[70ch] text-sm text-soft">
          {if @backup,
            do: "It is stopped while its data is copied.",
            else:
              "If it doesn't start, Homeyard goes back to the old file and images, but can't undo changes to its data."}
        </p>
      </form>

      <.button
        :if={@review && !@installing}
        type="button"
        class="self-start"
        phx-click="install"
        disabled={Enum.any?(@review.ports, & &1.problem)}
        phx-disable-with={if @app, do: "Saving…", else: "Installing…"}
      >
        {cond do
          @app -> "Save and restart"
          @review.warnings == [] -> "Install"
          true -> "Install anyway"
        end}
      </.button>
    </main>
    """
  end

  attr :review, :map, required: true
  attr :disabled, :boolean, required: true, doc: "whether folders can't be changed now"

  defp review(assigns) do
    ~H"""
    <section
      :if={@review.warnings != []}
      id="warnings"
      class="card border-warn/60 px-5 py-4"
    >
      <h2 class="font-semibold text-warn">Only use this if you trust it</h2>
      <ul class="mt-2 list-disc space-y-1 pl-5">
        <li :for={warning <- @review.warnings} class="[overflow-wrap:anywhere]">{warning}</li>
      </ul>
    </section>
    <section id="review" class="card px-5 py-4">
      <h2 class="font-semibold">What it does</h2>
      <dl class="mt-2 divide-y divide-ink/10">
        <.fact label="Runs">
          <p :for={service <- @review.services}>
            {service.name} <span class="ml-1 font-mono text-sm text-soft">{service.image}</span>
          </p>
        </.fact>
        <.fact label="Ports">
          <p :if={@review.ports == []}>None</p>
          <form
            :if={@review.ports != []}
            id="ports-form"
            phx-change="set-ports"
            phx-submit="set-ports"
            autocomplete="off"
            class="flex flex-col gap-3"
          >
            <div :for={port <- @review.ports} class="flex flex-wrap items-center gap-x-3 gap-y-1">
              <input
                type="text"
                inputmode="numeric"
                id={"port-#{port.key}"}
                name={"ports[#{port.key}]"}
                value={port.chosen || port.original}
                placeholder="Any"
                maxlength="11"
                disabled={@disabled}
                phx-debounce="500"
                aria-label={"Port on this machine for port #{port.target} of #{port.service}"}
                aria-invalid={port.problem && "true"}
                class={[
                  "min-h-[44px] w-[110px] rounded-xl bg-field font-mono text-sm text-ink",
                  if(port.problem, do: "border-warn", else: "border-ink/30")
                ]}
              />
              <div class="min-w-0 flex-1 basis-[180px]">
                <p>
                  Port {port.target} of {port.service}{if port.protocol != "tcp",
                    do: " (#{port.protocol})"}
                </p>
                <p :if={!port.problem} class="text-sm text-soft">{port_note(port)}</p>
                <p :if={port.problem} role="alert" class="text-sm text-warn">{port.problem}</p>
              </div>
            </div>
          </form>
        </.fact>
        <.fact label="Folders">
          <p :if={@review.folders == []}>None</p>
          <ul class="flex flex-col gap-3">
            <.place
              :for={folder <- @review.folders}
              place={folder}
              name={folder.key}
              disabled={@disabled}
              change="Change"
              undo={if folder.kind == :own, do: "Use the app's own folder", else: "Undo"}
            >
              {folder_note(folder)}
            </.place>
          </ul>
        </.fact>
        <.fact label="Docker volumes">
          <p :if={@review.volumes == []}>None</p>
          <ul class="flex flex-col gap-3">
            <.place
              :for={volume <- @review.volumes}
              place={volume}
              name={volume.name}
              disabled={@disabled}
              change="Use a folder instead"
              undo="Use the volume"
            >
              {if volume.chosen, do: "Not in backups. A database may not work on a network drive."}
            </.place>
          </ul>
        </.fact>
      </dl>
    </section>
    """
  end

  attr :place, :map, required: true
  attr :name, :string, required: true
  attr :disabled, :boolean, required: true
  attr :change, :string, required: true
  attr :undo, :string, required: true
  slot :inner_block, required: true

  # A folder or a volume, that can be somewhere else than the file says
  defp place(assigns) do
    ~H"""
    <li class="flex flex-wrap items-start justify-between gap-x-4">
      <div class="min-w-0 flex-1 basis-[220px]">
        <p class="font-mono text-sm leading-6">{@place.chosen || @name}</p>
        <p :if={@place.chosen} class="text-sm text-soft">
          Instead of <span class="font-mono">{@name}</span>
        </p>
        <p class="text-sm text-soft">{render_slot(@inner_block)}</p>
      </div>
      <div :if={@place.changeable && !@disabled} class="flex flex-wrap gap-x-4">
        <button
          type="button"
          phx-click="pick-folder"
          phx-value-key={@place.key}
          aria-label={"#{if @place.chosen, do: "Change", else: @change}: #{@name}"}
          class={link_class()}
        >
          {if @place.chosen, do: "Change", else: @change}
        </button>
        <button
          :if={@place.chosen}
          type="button"
          phx-click="reset-folder"
          phx-value-key={@place.key}
          aria-label={"#{@undo}: #{@name}"}
          class={link_class()}
        >
          {@undo}
        </button>
      </div>
    </li>
    """
  end

  defp link_class,
    do: "min-h-[44px] text-sm font-medium underline underline-offset-4 sm:min-h-[24px]"

  defp folder_note(%{chosen: nil, kind: :own}), do: "In the app's own folder"
  defp folder_note(%{chosen: nil, kind: :system, read_only: true}), do: "Only read"
  defp folder_note(%{chosen: nil, kind: :system}), do: nil

  defp folder_note(%{chosen: nil, missing: true}),
    do: "This folder isn't there. Pick the one you want to use, or Docker makes an empty one."

  defp folder_note(%{read_only: true}), do: "Only read. Not in backups."
  defp folder_note(_folder), do: "Not in backups"

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp fact(assigns) do
    ~H"""
    <div class="grid gap-x-5 gap-y-1 py-2.5 sm:grid-cols-[130px_1fr]">
      <dt class="text-soft">{@label}</dt>
      <dd class="min-w-0 [overflow-wrap:anywhere]">{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :help, :string, default: nil
  slot :inner_block, required: true

  defp field(assigns) do
    ~H"""
    <div class="min-w-0">
      <label for={@id} class="mb-1 block text-sm font-medium [overflow-wrap:anywhere]">
        {@label}
      </label>
      {render_slot(@inner_block)}
      <p :if={@help} class="mt-1 text-sm text-soft">{@help}</p>
    </div>
    """
  end

  defp start_path(%{kind: :folder, missing: false, key: path}), do: path
  defp start_path(_place), do: nil

  defp input_class,
    do: "min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink placeholder:text-soft"

  defp variable_help(_variable, value) when value != "", do: nil
  defp variable_help(%{required: true}, _value), do: "Needed"
  defp variable_help(%{default: ""}, _value), do: "Has no value yet"
  defp variable_help(_variable, _value), do: "Uses the value shown when left empty"

  defp port_note(port) do
    who =
      case port.address do
        address when address in ["127.0.0.1", "::1"] -> "For only this machine"
        address when address in ["0.0.0.0", "::"] -> "For every device on your network"
        address -> "Through #{address}"
      end

    cond do
      port.chosen && port.original != "" -> "#{who}, instead of #{port.original}"
      port.port == "" -> "#{who}. Docker picks a free one each time."
      true -> who
    end
  end
end
