defmodule HomeyardWeb.HomeLive.WidgetForm do
  @moduledoc """
  A dialog to add a widget that gets its data from somewhere else, or to change
  one, when it gets the `instance`. With a `kind` it is only for that one, and `url`
  is what to fill in as its address.

  Sends `{:widget_saved, id}` or `{:widget_deleted, id}` to the page, which gets a
  `close-widget-form` event when the dialog is closed.
  """
  use HomeyardWeb, :live_component

  alias Homeyard.Widgets
  alias HomeyardWeb.Widgets.Custom

  # Keeps what is filled in when the page is updated
  @impl true
  def update(_assigns, %{assigns: %{definitions: _}} = socket), do: {:ok, socket}

  def update(%{instance: instance} = assigns, socket) do
    socket =
      assign(socket,
        id: assigns.id,
        instance: instance,
        definitions: Widgets.definitions(),
        kind: assigns[:kind],
        url: assigns[:url]
      )

    kind = if instance, do: instance.kind, else: assigns[:kind]
    {:ok, open(socket, kind && Widgets.definition(kind))}
  end

  defp open(socket, definition) do
    instance = socket.assigns.instance

    # Secrets aren't sent to the browser
    values =
      for setting <- (definition && definition.settings) || [], into: %{} do
        saved = instance && setting.type != :secret && instance.settings[setting.id]
        url = setting.type == :url && socket.assigns.url
        {setting.id, saved || url || List.first(setting.options) || ""}
      end

    socket
    |> assign(
      definition: definition,
      title: (instance && instance.title) || (definition && definition.name),
      values: values,
      error: nil,
      checked: nil
    )
    |> assign_origin()
  end

  defp assign_origin(%{assigns: %{definition: nil}} = socket), do: assign(socket, :origin, nil)

  defp assign_origin(%{assigns: assigns} = socket) do
    case Widgets.origin(assigns.definition, assigns.values) do
      {:ok, origin} -> assign(socket, :origin, origin)
      {:error, _} -> assign(socket, :origin, nil)
    end
  end

  @impl true
  def handle_event("choose", %{"kind" => kind}, socket),
    do: {:noreply, open(socket, Widgets.definition(kind))}

  def handle_event("back", _params, socket), do: {:noreply, open(socket, nil)}
  def handle_event("change", params, socket), do: {:noreply, fill(socket, params)}

  # The first time tries the settings, and the second time saves them
  def handle_event("submit", params, socket) do
    socket = fill(socket, params)

    case socket.assigns.checked do
      nil -> {:noreply, check(socket)}
      :checking -> {:noreply, socket}
      checked -> {:noreply, save(socket, checked)}
    end
  end

  def handle_event("delete", _params, socket) do
    :ok = Widgets.delete(socket.assigns.instance.id)
    send(self(), {:widget_deleted, socket.assigns.instance.id})
    {:noreply, socket}
  end

  defp fill(socket, params) do
    input = Map.merge(params["settings"] || %{}, params["secret"] || %{})
    values = Map.merge(socket.assigns.values, Map.take(input, Map.keys(socket.assigns.values)))
    socket = assign(socket, :title, params["title"] || "")

    if values == socket.assigns.values,
      do: socket,
      else:
        socket
        |> cancel_async(:check)
        |> assign(values: values, checked: nil, error: nil)
        |> assign_origin()
  end

  defp check(%{assigns: assigns} = socket) do
    case Widgets.validate(assigns.definition, assigns.values, assigns.instance) do
      {:ok, settings, origin} ->
        definition = assigns.definition

        socket
        |> assign(checked: :checking, error: nil)
        |> start_async(:check, fn -> Widgets.check(definition, settings, origin) end)

      {:error, message} ->
        assign(socket, :error, message)
    end
  end

  defp save(%{assigns: assigns} = socket, checked) do
    case Widgets.validate(assigns.definition, assigns.values, assigns.instance) do
      {:ok, settings, origin} ->
        attrs = %{
          kind: assigns.definition.id,
          title: title(assigns),
          settings: settings,
          origin: origin
        }

        attrs = if assigns.instance, do: Map.put(attrs, :id, assigns.instance.id), else: attrs
        send(self(), {:widget_saved, Widgets.save(attrs, checked).id})
        socket

      {:error, message} ->
        assign(socket, checked: nil, error: message)
    end
  end

  defp title(assigns) do
    case assigns.title |> String.trim() |> String.slice(0, 60) do
      "" -> assigns.definition.name
      title -> title
    end
  end

  @impl true
  def handle_async(:check, {:ok, checked}, socket),
    do: {:noreply, assign(socket, :checked, checked)}

  # Changing something cancels the check
  def handle_async(:check, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:check, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, :checked, {:error, "Something went wrong"})}

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <.modal id={@id} show on_cancel={JS.push("close-widget-form")}>
        <h2 id={"#{@id}-title"} class="pr-8 text-xl font-semibold">
          {cond do
            @instance -> "Change #{@instance.title}"
            @definition -> "Add #{@definition.name}"
            true -> "Add a widget"
          end}
        </h2>
        <p id={"#{@id}-description"} class="mt-1 text-soft">
          {cond do
            @definition -> @definition.description
            @instance -> "This kind of widget is gone. You can only delete it."
            true -> "These get their data from an app or a service."
          end}
        </p>
        <ul :if={!@definition and !@instance} class="mt-5 flex flex-col gap-2">
          <li :for={definition <- @definitions}>
            <button
              type="button"
              phx-click="choose"
              phx-value-kind={definition.id}
              phx-target={@myself}
              class="w-full rounded-xl border border-ink/20 px-4 py-3 text-left hover:bg-ink/10"
            >
              <span class="block font-medium">{definition.name}</span>
              <span class="block text-sm text-soft">{definition.description}</span>
            </button>
          </li>
        </ul>
        <form
          :if={@definition}
          id={"#{@id}-form"}
          phx-change="change"
          phx-submit="submit"
          phx-target={@myself}
          autocomplete="off"
          class="mt-5 flex flex-col gap-4"
        >
          <.field id={"#{@id}-name"} label="Name" help="Shown above the widget">
            <input
              type="text"
              id={"#{@id}-name"}
              name="title"
              value={@title}
              maxlength="60"
              class={input_class()}
            />
          </.field>
          <.field
            :for={setting <- @definition.settings}
            id={"#{@id}-#{setting.id}"}
            label={if setting.optional, do: "#{setting.label} (optional)", else: setting.label}
            help={setting.help}
          >
            <select
              :if={setting.type == :choice}
              id={"#{@id}-#{setting.id}"}
              name={"settings[#{setting.id}]"}
              class={input_class()}
            >
              <option
                :for={option <- setting.options}
                value={option}
                selected={option == @values[setting.id]}
              >
                {String.capitalize(option)}
              </option>
            </select>
            <input
              :if={setting.type != :choice}
              type={if setting.type == :secret, do: "password", else: "text"}
              id={"#{@id}-#{setting.id}"}
              name={"#{if setting.type == :secret, do: "secret", else: "settings"}[#{setting.id}]"}
              value={@values[setting.id]}
              placeholder={if setting.type == :secret and @instance, do: "Not changed"}
              autocomplete={if setting.type == :secret, do: "new-password", else: "off"}
              autocapitalize="off"
              spellcheck="false"
              inputmode={if setting.type == :url, do: "url"}
              class={input_class()}
            />
          </.field>
          <p class="text-sm text-soft [overflow-wrap:anywhere]">
            <%= if @origin do %>
              Homeyard will contact <span class="font-mono text-ink">{@origin}</span>
              and nothing else for this widget, and sends it what you fill in here.
            <% else %>
              Fill in the address to see what Homeyard will contact.
            <% end %>
          </p>
          <div role="status">
            <div :if={match?({:ok, _}, @checked)}>
              <p class="mb-2 text-sm text-soft">It works, and looks like this:</p>
              <div class="max-w-[260px]">
                <Custom.card title={title(assigns)} shown={elem(@checked, 1)} />
              </div>
            </div>
          </div>
          <p :if={message = error(assigns)} role="alert" class="text-warn [overflow-wrap:anywhere]">
            {message}
          </p>
          <div class="flex flex-wrap gap-2">
            <.button type="submit" disabled={@checked == :checking}>
              {case {@checked, @instance} do
                {nil, _} -> "Check"
                {:checking, _} -> "Checking…"
                {{:ok, _}, nil} -> "Add"
                {{:ok, _}, _} -> "Save"
                {{:error, _}, nil} -> "Add anyway"
                {{:error, _}, _} -> "Save anyway"
              end}
            </.button>
            <.button
              :if={!@instance && !@kind}
              type="button"
              variant="secondary"
              phx-click="back"
              phx-target={@myself}
            >
              Back
            </.button>
            <.delete_button :if={@instance} target={@myself} />
          </div>
        </form>
        <div :if={@instance && !@definition} class="mt-5">
          <.delete_button target={@myself} />
        </div>
      </.modal>
    </div>
    """
  end

  attr :target, :any, required: true

  defp delete_button(assigns) do
    ~H"""
    <.button
      type="button"
      variant="secondary"
      phx-click="delete"
      phx-target={@target}
      data-confirm="Delete this widget and its settings?"
    >
      Delete
    </.button>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :help, :string, default: nil
  slot :inner_block, required: true

  defp field(assigns) do
    ~H"""
    <div>
      <label for={@id} class="mb-1 block text-sm font-medium">{@label}</label>
      {render_slot(@inner_block)}
      <p :if={@help} class="mt-1 text-sm text-soft">{@help}</p>
    </div>
    """
  end

  defp input_class,
    do: "min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink placeholder:text-soft"

  defp error(%{error: error}) when error != nil, do: error
  defp error(%{checked: {:error, error}}), do: error
  defp error(_assigns), do: nil
end
