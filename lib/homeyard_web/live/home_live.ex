defmodule HomeyardWeb.HomeLive do
  use HomeyardWeb, :live_view

  import HomeyardWeb.ContainerLive.Components
  import HomeyardWeb.Widget, only: [widget: 1]

  alias Homeyard.Apps
  alias Homeyard.Containers.Container
  alias Homeyard.Clock
  alias Homeyard.Home
  alias Homeyard.Metrics
  alias Homeyard.Widgets
  alias Homeyard.Widgets.Poller
  alias HomeyardWeb.ContainerLive.Actions
  alias HomeyardWeb.HomeLive.WidgetForm
  alias HomeyardWeb.Widget

  @refresh_after :timer.seconds(3)

  # The number of measurements in the graphs
  @history 40

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Actions.subscribe()
      Home.subscribe()
      Process.send_after(self(), :refresh, 500)
    end

    custom = if connected?(socket), do: Poller.watch(), else: Poller.views()

    {:ok,
     socket
     |> assign(
       active_tab: :home,
       custom: custom,
       form: nil,
       home: Home.layout(),
       apps: Home.Apps.get(),
       editing: false,
       moved: nil,
       clock: Clock.format(),
       page_title: "Home",
       notice_id: nil,
       ask_access: Apps.access() == "127.0.0.1" and not Apps.access_chosen?(),
       cpu_history: [],
       memory_history: [],
       metrics: Metrics.sample()
     )
     |> Actions.load()}
  end

  @impl true
  def handle_params(_params, uri, socket),
    do: {:noreply, assign(socket, :host, URI.parse(uri).host)}

  @impl true
  def handle_event("notice", %{"id" => id}, socket),
    do: {:noreply, assign(socket, :notice_id, id)}

  def handle_event("close-notice", _params, socket),
    do: {:noreply, assign(socket, :notice_id, nil)}

  def handle_event("allow-access", _params, socket) do
    :ok = Apps.put_access("0.0.0.0")
    others = Apps.list_other_access()
    for app <- others, do: Apps.apply_access(app.id)

    # The settings show when those are done, and which of them failed
    if others == [],
      do: {:noreply, assign(socket, :ask_access, false)},
      else: {:noreply, push_navigate(socket, to: ~p"/settings/apps")}
  end

  def handle_event("keep-access", _params, socket) do
    :ok = Apps.put_access("127.0.0.1")
    {:noreply, assign(socket, :ask_access, false)}
  end

  def handle_event("start", %{"id" => id}, socket) do
    :ok = Actions.run("start", id)
    {:noreply, socket}
  end

  def handle_event("edit", _params, socket),
    do: {:noreply, assign(socket, editing: true, notice_id: nil, moved: nil)}

  def handle_event("done", _params, socket),
    do:
      {:noreply,
       socket |> assign(editing: false, form: nil, custom: Poller.views()) |> Actions.load()}

  def handle_event("reset", _params, socket),
    do:
      {:noreply,
       assign(socket, home: Home.reset(), apps: Home.Apps.reset(), moved: "Everything is reset")}

  def handle_event("add", %{"id" => id}, socket),
    do: {:noreply, change(socket, id, &Home.add/1, "added")}

  def handle_event("remove", %{"id" => id}, socket),
    do: {:noreply, change(socket, id, &Home.remove/1, "removed")}

  def handle_event("move", %{"id" => id, "area" => area, "index" => index}, socket)
      when area in ["main", "side"] and is_integer(index) do
    area = String.to_existing_atom(area)
    {:noreply, change(socket, id, &Home.move(&1, area, index), "moved")}
  end

  def handle_event("move-app", %{"key" => key, "index" => index}, socket) when is_integer(index),
    do: {:noreply, change_app(socket, key, &Home.Apps.move(key, index, &1), "moved")}

  def handle_event("shift-app", %{"key" => key, "direction" => direction}, socket)
      when direction in ["left", "right"] do
    direction = String.to_existing_atom(direction)

    {:noreply,
     socket
     |> change_app(key, &Home.Apps.shift(key, direction, &1), "moved")
     |> push_event("focus-app", %{key: key, direction: direction})}
  end

  def handle_event("hide-app", %{"key" => key}, socket),
    do: {:noreply, change_app(socket, key, fn _shown -> Home.Apps.hide(key) end, "hidden")}

  def handle_event("show-app", %{"key" => key}, socket),
    do: {:noreply, change_app(socket, key, fn _shown -> Home.Apps.show(key) end, "shown")}

  def handle_event("new-widget", _params, socket),
    do: {:noreply, assign(socket, :form, %{instance: nil})}

  def handle_event("configure", %{"id" => id}, socket) do
    instance = Widgets.get(id)
    {:noreply, assign(socket, :form, instance && %{instance: instance})}
  end

  def handle_event("close-widget-form", _params, socket),
    do: {:noreply, assign(socket, :form, nil)}

  # The button that was used moves along, and would otherwise lose the focus
  def handle_event("shift", %{"id" => id, "direction" => direction}, socket)
      when direction in ["up", "down", "across"] do
    direction = String.to_existing_atom(direction)

    {:noreply,
     socket
     |> change(id, &Home.shift(&1, direction), "moved")
     |> push_event("focus-widget", %{id: id, direction: direction})}
  end

  defp change(socket, id, fun, what),
    do: assign(socket, home: fun.(id), moved: "#{Widget.name(id, socket.assigns.custom)} #{what}")

  defp change_app(socket, key, fun, what) do
    %{containers: containers, apps: apps} = socket.assigns

    if container = Enum.find(containers, &(Home.Apps.key(&1) == key)) do
      {shown, _hidden} = Home.Apps.arrange(containers, apps)
      apps = shown |> Enum.map(&Home.Apps.key/1) |> fun.()
      assign(socket, apps: apps, moved: "#{container.name} #{what}")
    else
      socket
    end
  end

  # A widget that is being dragged would jump back when the page is updated
  @impl true
  def handle_info(:refresh, %{assigns: %{editing: true}} = socket) do
    Process.send_after(self(), :refresh, @refresh_after)
    {:noreply, socket}
  end

  def handle_info(message, %{assigns: %{editing: true}} = socket)
      when message == :containers_refresh or elem(message, 0) == :container_status_update,
      do: {:noreply, socket}

  def handle_info({:widgets_changed, _custom}, %{assigns: %{editing: true}} = socket),
    do: {:noreply, socket}

  def handle_info({:widgets_changed, custom}, socket),
    do: {:noreply, assign(socket, :custom, custom)}

  def handle_info({:widget_saved, id}, socket) do
    new? = socket.assigns.form && socket.assigns.form.instance == nil
    socket = assign(socket, form: nil, custom: Poller.views())
    {:noreply, if(new?, do: change(socket, id, &Home.add/1, "added"), else: socket)}
  end

  def handle_info({:widget_deleted, id}, socket) do
    socket = change(socket, id, &Home.remove/1, "deleted")
    {:noreply, assign(socket, form: nil, custom: Poller.views())}
  end

  def handle_info({:home_changed, layout}, socket),
    do: {:noreply, assign(socket, :home, layout)}

  def handle_info({:home_apps_changed, apps}, socket),
    do: {:noreply, assign(socket, :apps, apps)}

  def handle_info(:refresh, socket) do
    {:noreply, start_async(socket, :refresh, fn -> {Metrics.sample(), Actions.fetch()} end)}
  end

  def handle_info(:containers_refresh, socket), do: {:noreply, Actions.load(socket)}

  def handle_info({:container_status_update, {id, status}}, socket),
    do: {:noreply, Actions.put_status(socket, id, status)}

  @impl true
  def handle_async(:refresh, result, socket) do
    Process.send_after(self(), :refresh, @refresh_after)

    case result do
      {:ok, {metrics, containers}} ->
        {:noreply, socket |> put_metrics(metrics) |> Actions.put_fetched(containers)}

      {:exit, _reason} ->
        {:noreply, socket}
    end
  end

  defp put_metrics(socket, metrics) do
    cpu = Metrics.cpu_percent(socket.assigns.metrics.cpu_times, metrics.cpu_times)
    memory = metrics.memory && 100 * metrics.memory.used / metrics.memory.total

    socket
    |> assign(:metrics, metrics)
    |> update(:cpu_history, &add_history(&1, cpu))
    |> update(:memory_history, &add_history(&1, memory))
  end

  defp add_history(history, nil), do: history
  defp add_history(history, value), do: Enum.take(history ++ [value], -@history)

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, :notice, Enum.find(assigns.containers, &(&1.id == assigns.notice_id)))

    ~H"""
    <main id="home" class="flex w-full max-w-[1180px] flex-1 flex-col gap-6 pt-6 text-base">
      <.toolbar :if={@editing} unused={Home.unused(@home)} custom={@custom} />
      <p role="status" class="sr-only">{@editing && @moved}</p>
      <.access_question :if={@ask_access and not @editing and not this_machine?(@host)} />
      <p :if={@home.main == [] and @home.side == [] and not @editing} class="glass px-6 py-5">
        There are no widgets here.
      </p>
      <div class="flex flex-wrap items-start gap-x-[72px] gap-y-12">
        <.area
          :for={
            {area, class} <- [
              {:main, "flex-[999_1_480px] gap-y-12"},
              {:side, "flex-[1_1_340px] gap-y-[18px]"}
            ]
          }
          :if={@editing or @home[area] != []}
          id={area}
          editing={@editing}
          class={class}
        >
          <.item
            :for={id <- @home[area]}
            :if={@editing or Widget.available?(id, assigns)}
            id={id}
            name={Widget.name(id, @custom)}
            size={Widget.size(id, @custom)}
            editing={@editing}
          >
            <.widget
              :if={Widget.available?(id, assigns)}
              id={id}
              clock={@clock}
              containers={@containers}
              docker_error={@docker_error}
              host={@host}
              metrics={@metrics}
              cpu_history={@cpu_history}
              memory_history={@memory_history}
              custom={@custom}
              apps={@apps}
              editing={@editing}
            />
            <p :if={not Widget.available?(id, assigns)} class="glass px-6 py-5">
              {Widget.name(id, @custom)} {if Widget.custom?(id),
                do: "is gone",
                else: "can't be measured here"}
            </p>
          </.item>
        </.area>
      </div>
      <button
        :if={!@editing}
        type="button"
        phx-click="edit"
        class="glass mt-auto inline-flex min-h-[44px] items-center gap-2 self-end px-5 text-sm font-medium"
      >
        <.icon name="hero-pencil-square-mini" /> Edit
      </button>
    </main>
    <div
      role="status"
      class="pointer-events-none fixed inset-x-0 bottom-32 z-20 flex justify-center px-4"
    >
      <.notice :if={@notice} container={@notice} host={@host} />
    </div>
    <.live_component :if={@form} module={WidgetForm} id="widget-form" instance={@form.instance} />
    """
  end

  # Homeyard is open to other devices here, and its apps aren't
  defp access_question(assigns) do
    ~H"""
    <section
      id="access-question"
      aria-labelledby="access-question-title"
      class="glass flex flex-wrap items-center gap-x-6 gap-y-3 px-6 py-5"
    >
      <div class="min-w-0 flex-[1_1_320px]">
        <h2 id="access-question-title" class="font-semibold">
          Open your apps from other devices too?
        </h2>
        <p class="mt-1 max-w-[70ch]">
          Your apps only open on the server itself. If you allow your network, anyone on it can open
          them, and those that you installed restart. Some let the first visitor create the account,
          so set those up right away. You can change this in the settings.
        </p>
      </div>
      <div class="flex flex-wrap gap-2">
        <.button type="button" phx-click="allow-access">Allow my network</.button>
        <.button type="button" variant="secondary" phx-click="keep-access">
          Only the server
        </.button>
      </div>
    </section>
    """
  end

  attr :unused, :list, required: true
  attr :custom, :map, required: true

  defp toolbar(assigns) do
    ~H"""
    <section
      aria-label="Edit the home screen"
      class="glass sticky top-4 z-20 flex flex-wrap items-center gap-x-6 gap-y-3 px-5 py-3"
    >
      <p class="min-w-0 flex-[1_1_220px] text-sm">Drag the widgets and apps, or use their buttons.</p>
      <div class="flex flex-wrap items-center gap-2">
        <.button
          :for={id <- @unused}
          type="button"
          variant="secondary"
          phx-click="add"
          phx-value-id={id}
          aria-label={"Add #{Widget.name(id, @custom)}"}
        >
          <.icon name="hero-plus-mini" /> {Widget.name(id, @custom)}
        </.button>
        <.button type="button" variant="secondary" phx-click="new-widget">
          <.icon name="hero-plus-mini" /> New widget
        </.button>
      </div>
      <div class="flex gap-2">
        <.button
          type="button"
          variant="secondary"
          phx-click="reset"
          data-confirm="Put all widgets and apps back in their first places? Your own widgets are kept."
        >
          Reset
        </.button>
        <.button type="button" phx-click="done">Done</.button>
      </div>
    </section>
    """
  end

  attr :id, :atom, required: true
  attr :editing, :boolean, required: true
  attr :class, :string, required: true
  slot :inner_block, required: true

  defp area(assigns) do
    ~H"""
    <div
      id={"area-#{@id}"}
      phx-hook="HomeAreaHook"
      data-area={@id}
      data-editing={@editing}
      class={[
        "grid min-w-0 grid-cols-2 items-start gap-x-[18px]",
        @class,
        @editing &&
          "min-h-[160px] rounded-[calc(26px*var(--corner))] outline-dashed outline-2 outline-offset-8 outline-ink/40"
      ]}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :size, :atom, required: true
  attr :editing, :boolean, required: true
  slot :inner_block, required: true

  defp item(assigns) do
    ~H"""
    <div
      id={"widget-#{@id}"}
      data-widget={@id}
      class={[
        "relative min-w-0",
        @size == :wide && "col-span-2",
        @editing && "cursor-grab select-none"
      ]}
    >
      <div
        inert={@editing and not Widget.editable?(@id)}
        class={
          @editing &&
            if(Widget.editable?(@id), do: "px-3 pb-5 pt-16", else: "min-h-[72px] opacity-60")
        }
      >
        {render_slot(@inner_block)}
      </div>
      <div
        :if={@editing}
        role="group"
        aria-label={@name}
        class={[
          "absolute inset-0 flex justify-center rounded-[calc(26px*var(--corner))] ring-1 ring-ink/40",
          if(Widget.editable?(@id),
            do: "pointer-events-none items-start pt-2.5",
            else: "items-center"
          )
        ]}
      >
        <span class="toast pointer-events-auto flex max-w-full p-0.5">
          <.item_button id={@id} name={@name} direction="up" icon="hero-arrow-up-mini" label="up" />
          <.item_button
            id={@id}
            name={@name}
            direction="down"
            icon="hero-arrow-down-mini"
            label="down"
          />
          <.item_button
            id={@id}
            name={@name}
            direction="across"
            icon="hero-arrows-right-left-mini"
            label="to the other side"
          />
          <button
            :if={Widget.custom?(@id)}
            type="button"
            phx-click="configure"
            phx-value-id={@id}
            aria-label={"Change #{@name}"}
            title="Change"
            class={item_button_class()}
          >
            <.icon name="hero-cog-6-tooth-mini" />
          </button>
          <button
            type="button"
            phx-click="remove"
            phx-value-id={@id}
            aria-label={"Remove #{@name}"}
            title="Remove"
            class={item_button_class()}
          >
            <.icon name="hero-x-mark-mini" />
          </button>
        </span>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :direction, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true

  defp item_button(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="shift"
      phx-value-id={@id}
      phx-value-direction={@direction}
      data-direction={@direction}
      aria-label={"Move #{@name} #{@label}"}
      title={"Move #{@label}"}
      class={item_button_class()}
    >
      <.icon name={@icon} />
    </button>
    """
  end

  defp item_button_class,
    do: "flex h-9 w-9 min-w-0 items-center justify-center rounded-full hover:bg-dialog/10"

  attr :container, Container, required: true
  attr :host, :string, required: true

  defp notice(assigns) do
    assigns =
      assign(assigns,
        state: Container.state(assigns.container),
        url: app_url(assigns.container, assigns.host),
        only_on_server?: only_on_server?(assigns.container, assigns.host)
      )

    ~H"""
    <div class="toast pointer-events-auto flex min-h-[56px] flex-wrap items-center gap-x-3 gap-y-2 py-1.5 pl-6 pr-2 text-base">
      <span class="pr-2 font-medium [overflow-wrap:anywhere]">
        {if @only_on_server?,
          do: "#{@container.name} only opens on the server itself",
          else: notice_text(@container, @state, @url)}
      </span>
      <button
        :if={@state == :stopped}
        type="button"
        phx-click="start"
        phx-value-id={@container.id}
        class={notice_action()}
      >
        Start
      </button>
      <a :if={@url} href={@url} target="_blank" rel="noopener" class={notice_action()}>Open</a>
      <.link
        :if={@state in [:running, :crashing] and is_nil(@url)}
        navigate={~p"/manage/#{@container.id}"}
        class={notice_action()}
      >
        {if @only_on_server?, do: "Change", else: "See logs"}
      </.link>
      <button
        type="button"
        phx-click="close-notice"
        aria-label="Close"
        class="flex h-11 w-11 items-center justify-center rounded-full hover:bg-dialog/10"
      >
        <.icon name="hero-x-mark-mini" />
      </button>
    </div>
    """
  end

  defp notice_action,
    do:
      "inline-flex min-h-[44px] items-center rounded-full bg-accent px-[22px] font-semibold text-on-accent hover:bg-accent-dark"

  defp notice_text(container, :crashing, _url), do: "#{container.name} keeps restarting"
  defp notice_text(container, :running, nil), do: "#{container.name} has no web page to open"

  defp notice_text(container, _state, _url),
    do: "#{container.name} is #{String.downcase(status_label(container))}"
end
