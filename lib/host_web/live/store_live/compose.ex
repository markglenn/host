defmodule HostWeb.StoreLive.Compose do
  @moduledoc """
  Installs an app from a Compose file that the user pastes.

  The file is checked first, to show what it does and to ask for its variables.
  Changing anything means that it has to be checked again.
  """
  use HostWeb, :live_view

  alias Host.Apps
  alias Host.Apps.ComposeFile

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Apps.subscribe()

    {:ok,
     assign(socket,
       active_tab: :store,
       page_title: "Add an app",
       form: %{"name" => "", "logo" => "", "text" => "", "env_variables" => ""},
       # What was filled in, also for variables that the file doesn't use anymore
       values: Apps.suggested_variables(),
       variables: [],
       review: nil,
       error: nil,
       installing: nil,
       operation: nil
     )}
  end

  @impl true
  def handle_event("change", params, socket), do: {:noreply, change(socket, params)}

  def handle_event("check", params, socket) do
    socket = change(socket, params)

    case Apps.check_compose(attrs(socket.assigns)) do
      {:ok, review, variables} ->
        {:noreply, assign(socket, review: review, variables: variables, error: nil)}

      {:error, message, variables} ->
        {:noreply, assign(socket, review: nil, variables: variables, error: message)}
    end
  end

  def handle_event("install", _params, %{assigns: %{review: review}} = socket)
      when review != nil do
    case Apps.install_compose(attrs(socket.assigns)) do
      {:ok, id} -> {:noreply, assign(socket, installing: id, error: nil)}
      {:error, message} -> {:noreply, assign(socket, review: nil, error: message)}
    end
  end

  def handle_event("install", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:app_progress, id, progress}, %{assigns: %{installing: id}} = socket),
    do: {:noreply, assign(socket, :operation, progress)}

  def handle_info({:app_finished, id, :install, result}, %{assigns: %{installing: id}} = socket) do
    case result do
      :ok ->
        {:noreply, push_navigate(socket, to: ~p"/store/#{id}")}

      {:error, message} ->
        {:noreply, assign(socket, installing: nil, operation: nil, review: nil, error: message)}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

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

  defp attrs(%{form: form, values: values, variables: variables}) do
    # A service can use everything that is in the .env file
    names =
      Map.keys(ComposeFile.parse_variables(form["env_variables"])) ++
        Enum.map(variables, & &1.name) ++ Map.keys(Apps.suggested_variables())

    # An empty one would replace the default of the file
    values =
      for {name, value} <- Map.take(values, names), value != "", into: %{}, do: {name, value}

    %{name: form["name"], logo: form["logo"], text: form["text"], variables: values}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main class="panel flex w-full max-w-[900px] flex-col gap-5 px-5 py-6 sm:px-7">
      <.link
        navigate={~p"/store"}
        class="inline-flex min-h-[44px] items-center gap-1 self-start text-soft"
      >
        <.icon name="hero-chevron-left-mini" /> Store
      </.link>
      <div>
        <h1 class="text-[30px] font-semibold leading-tight tracking-[-0.01em]">Add an app</h1>
        <p class="mt-1 max-w-[70ch] text-soft">
          Many projects have a Compose file in their instructions. Paste it here, and Host shows what
          it does before it installs anything.
        </p>
      </div>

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
            help="Only if the project comes with one. Host asks for the ones that the Compose file uses."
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
          <p class="font-medium text-warn">This can't be installed yet</p>
          <p class="mt-1 whitespace-pre-line [overflow-wrap:anywhere]">{@error}</p>
        </div>

        <.button :if={!@review} type="submit" class="self-start" phx-disable-with="Checking…">
          Check
        </.button>
      </form>

      <.review :if={@review} review={@review} />

      <div :if={@operation} role="status" class="card px-5 py-4">
        <p class="font-medium">{HostWeb.StoreLive.Index.progress_text(@operation)}</p>
        <div class="mt-3 h-2 overflow-hidden rounded-full bg-ink/20">
          <div
            class={["h-full rounded-full bg-ok", !@operation.percent && "animate-pulse"]}
            style={"width: #{@operation.percent || 100}%"}
          />
        </div>
      </div>

      <.button
        :if={@review && !@installing}
        type="button"
        class="self-start"
        phx-click="install"
        phx-disable-with="Installing…"
      >
        {if @review.warnings == [], do: "Install", else: "Install anyway"}
      </.button>
    </main>
    """
  end

  attr :review, :map, required: true

  defp review(assigns) do
    ~H"""
    <section
      :if={@review.warnings != []}
      id="warnings"
      class="card border-warn/60 px-5 py-4"
    >
      <h2 class="font-semibold text-warn">Only install this if you trust it</h2>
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
          <p :for={port <- @review.ports}>{port_text(port)}</p>
        </.fact>
        <.fact label="Folders">
          <p :if={@review.folders == []}>None</p>
          <p :for={folder <- @review.folders}>
            <span class="font-mono text-sm">{folder.path}</span>
            <span :if={folder.read_only} class="text-soft">(only read)</span>
            <span :if={String.starts_with?(folder.path, ".")} class="text-soft">
              (in the app's own folder)
            </span>
          </p>
        </.fact>
        <.fact label="Docker volumes">
          {if @review.volumes == [], do: "None", else: Enum.join(@review.volumes, ", ")}
        </.fact>
      </dl>
      <p :if={@review.folders != []} class="mt-2 max-w-[70ch] text-sm text-soft">
        Backups have the volumes and the app's own folder, but not other folders.
      </p>
    </section>
    """
  end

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

  defp input_class,
    do: "min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink placeholder:text-soft"

  defp variable_help(_variable, value) when value != "", do: nil
  defp variable_help(%{required: true}, _value), do: "Needed"
  defp variable_help(%{default: ""}, _value), do: "Has no value yet"
  defp variable_help(_variable, _value), do: "Uses the value shown when left empty"

  defp port_text(port) do
    number = if port.port == "", do: "A free port", else: port.port
    protocol = if port.protocol == "tcp", do: "", else: " (#{port.protocol})"

    who =
      case port.address || Apps.access() do
        address when address in ["127.0.0.1", "::1"] -> "only this machine"
        address when address in ["0.0.0.0", "::"] -> "every device on your network"
        address -> "through #{address}"
      end

    "#{number}#{protocol}, for #{who}"
  end
end
