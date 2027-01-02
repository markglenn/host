defmodule HomeyardWeb.TerminalLive do
  @moduledoc """
  The window with all open terminals, in tabs that can show several next to each other.

  The shells themselves know in which tab they are, so each browser has the same ones
  and nothing is lost when the page is closed.
  """
  use HomeyardWeb, :live_view

  alias Homeyard.Containers.Container
  alias Homeyard.Terminals
  alias HomeyardWeb.ContainerLive.Actions

  @max_panes 4

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Actions.subscribe()
      Terminals.subscribe()
    end

    {:ok,
     socket
     |> assign(
       page_title: "Terminal",
       panes: [],
       tab: nil,
       # The pane that was used last, for each tab
       focused: %{},
       picker: false,
       search: ""
     )
     |> Actions.load()
     |> sync(), layout: false}
  end

  @impl true
  # From the button of a container. Without a connection, the shell it starts would be lost
  def handle_params(%{"container" => id}, _uri, socket) do
    if connected?(socket), do: send(self(), {:go_to, id})
    {:noreply, socket}
  end

  def handle_params(params, _uri, socket),
    do: {:noreply, socket |> assign(:tab, params["tab"]) |> keep_tab() |> focus()}

  @impl true

  def handle_event("open-picker", _params, socket),
    do: {:noreply, socket |> assign(picker: true, search: "") |> Actions.load()}

  def handle_event("close-picker", _params, socket), do: {:noreply, socket |> close_picker()}

  def handle_event("search", %{"search" => search}, socket),
    do: {:noreply, assign(socket, :search, search)}

  def handle_event("pick-first", %{"search" => search}, socket) do
    case found(socket.assigns.containers, search) do
      [container | _] -> {:noreply, go_to(socket, container.id)}
      [] -> {:noreply, socket}
    end
  end

  def handle_event("pick", %{"id" => id}, socket), do: {:noreply, go_to(socket, id)}
  def handle_event("new-tab", %{"id" => id}, socket), do: {:noreply, open_tab(socket, id)}

  def handle_event("split", params, socket) do
    current = current(socket.assigns)

    if current && can_split?(socket.assigns) do
      pane = new_pane(params["id"] || current.container_id, current.place)
      {:noreply, socket |> add_pane(pane) |> close_picker()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("arrange", _params, socket) do
    tab = socket.assigns.tab

    panes =
      Enum.map(socket.assigns.panes, fn pane ->
        if pane.place.tab == tab do
          place = %{pane.place | direction: other(pane.place.direction)}
          Terminals.place(pane.id, place)
          %{pane | place: place}
        else
          pane
        end
      end)

    {:noreply, socket |> assign(:panes, panes) |> focus()}
  end

  def handle_event("focus-pane", %{"id" => id}, socket) do
    case find(socket, id) do
      nil -> {:noreply, socket}
      pane -> {:noreply, put_focused(socket, pane)}
    end
  end

  # Takes the place of a shell that has ended
  def handle_event("restart-pane", %{"id" => id}, socket) do
    case find(socket, id) do
      nil ->
        {:noreply, socket}

      pane ->
        {:noreply, socket |> drop([pane.id]) |> add_pane(new_pane(pane.container_id, pane.place))}
    end
  end

  def handle_event("close-pane", %{"id" => id}, socket), do: {:noreply, close(socket, [id])}

  def handle_event("close-tab", %{"tab" => tab}, socket) do
    ids = for pane <- socket.assigns.panes, pane.place.tab == tab, do: pane.id
    {:noreply, close(socket, ids)}
  end

  @impl true
  def handle_info({:go_to, id}, socket), do: {:noreply, go_to(socket, id)}
  def handle_info(:terminals_changed, socket), do: {:noreply, sync(socket)}
  def handle_info(:containers_refresh, socket), do: {:noreply, Actions.load(socket)}

  def handle_info({:container_status_update, {id, status}}, socket),
    do: {:noreply, Actions.put_status(socket, id, status)}

  # To its terminal, when it has one
  defp go_to(socket, container_id) do
    case Enum.find(socket.assigns.panes, &(&1.container_id == container_id)) do
      nil -> open_tab(socket, container_id)
      pane -> socket |> put_focused(pane) |> close_picker() |> patch_to(pane.place.tab)
    end
  end

  defp open_tab(socket, container_id) do
    if Enum.any?(running(socket.assigns.containers), &(&1.id == container_id)) do
      pane = new_pane(container_id, Terminals.new_place())
      socket |> add_pane(pane) |> close_picker() |> patch_to(pane.place.tab)
    else
      socket
      |> put_flash(:error, "This container isn't running, so it can't have a terminal")
      |> close_picker()
      |> patch_to(socket.assigns.tab)
    end
  end

  defp patch_to(socket, nil), do: push_patch(socket, to: ~p"/terminal", replace: true)

  defp patch_to(socket, tab),
    do: push_patch(socket, to: ~p"/terminal?#{[tab: tab]}", replace: true)

  # The browser starts the shell, as that knows the size
  defp new_pane(container_id, place) do
    %{
      id: Ecto.UUID.generate(),
      container_id: container_id,
      started_at: DateTime.utc_now(),
      used: false,
      place: place
    }
  end

  defp add_pane(socket, pane) do
    socket
    |> assign(panes: sort([pane | socket.assigns.panes]), tab: pane.place.tab)
    |> put_focused(pane)
    |> focus()
  end

  defp close(socket, ids) do
    Enum.each(ids, &Terminals.stop/1)
    socket = socket |> drop(ids) |> keep_tab()
    if socket.assigns.panes == [], do: close_window(socket), else: focus(socket)
  end

  # A browser only does this for a window that Homeyard opened
  defp close_window(socket), do: push_event(socket, "close-window", %{})

  defp drop(socket, ids),
    do: assign(socket, :panes, Enum.reject(socket.assigns.panes, &(&1.id in ids)))

  # Adds the shells that others started. Those that are gone are removed, but one that
  # was never used stays, as it may say why it failed to start.
  defp sync(socket) do
    before = current(socket.assigns)

    open = Map.new(Terminals.list(), &{&1.id, &1})
    known = MapSet.new(socket.assigns.panes, & &1.id)

    kept =
      Enum.flat_map(socket.assigns.panes, fn pane ->
        cond do
          info = open[pane.id] -> [Map.take(info, Map.keys(pane))]
          pane.used -> []
          true -> [pane]
        end
      end)

    new =
      for {id, info} <- open,
          id not in known,
          do: Map.take(info, [:id, :container_id, :started_at, :used, :place])

    socket = socket |> assign(:panes, sort(kept ++ new)) |> keep_tab()
    now = current(socket.assigns)
    socket = if before && !now, do: close_window(socket), else: socket

    if before && now && before.id != now.id && !socket.assigns.picker,
      do: focus(socket),
      else: socket
  end

  defp sort(panes),
    do: Enum.sort_by(panes, &{&1.place.tab, DateTime.to_unix(&1.started_at, :microsecond), &1.id})

  # When a tab is gone, the one before it is shown
  defp keep_tab(socket) do
    tabs = Enum.map(tabs(socket.assigns.panes), &elem(&1, 0))
    tab = socket.assigns.tab

    if tab in tabs do
      socket
    else
      previous = tab && tabs |> Enum.filter(&(&1 < tab)) |> List.last()
      assign(socket, :tab, previous || List.first(tabs))
    end
  end

  defp put_focused(socket, pane),
    do: assign(socket, :focused, Map.put(socket.assigns.focused, pane.place.tab, pane.id))

  defp focus(socket) do
    case current(socket.assigns) do
      nil -> socket
      pane -> push_event(socket, "focus-terminal", %{id: pane.id})
    end
  end

  defp close_picker(socket), do: socket |> assign(picker: false, search: "") |> focus()

  defp find(socket, id), do: Enum.find(socket.assigns.panes, &(&1.id == id))

  defp current(%{panes: panes, tab: tab, focused: focused}) do
    panes = Enum.filter(panes, &(&1.place.tab == tab))
    Enum.find(panes, List.last(panes), &(&1.id == focused[tab]))
  end

  defp can_split?(%{panes: panes, tab: tab}),
    do: Enum.count(panes, &(&1.place.tab == tab)) in 1..(@max_panes - 1)

  defp tabs(panes) do
    panes
    |> Enum.chunk_by(& &1.place.tab)
    |> Enum.map(&{hd(&1).place.tab, &1})
  end

  defp direction(panes), do: hd(panes).place.direction

  defp other(:row), do: :column
  defp other(:column), do: :row

  defp running(containers), do: Enum.filter(containers, &(Container.state(&1) == :running))

  # Each word has to be somewhere. Those that start with the text come first
  defp found(containers, search) do
    search = search |> String.trim() |> String.downcase()
    words = String.split(search)

    containers
    |> running()
    |> Enum.filter(fn container ->
      text =
        String.downcase("#{container.name} #{container.compose_project} #{container.image}")

      Enum.all?(words, &String.contains?(text, &1))
    end)
    |> Enum.sort_by(&(not String.starts_with?(String.downcase(&1.name), search)))
  end

  defp name(pane, containers) do
    case Enum.find(containers, &(&1.id == pane.container_id)) do
      nil -> String.slice(pane.container_id, 0, 12)
      container -> container.name
    end
  end

  # Tabs with the same containers get a number
  defp titled_tabs(panes, containers) do
    {tabs, _seen} =
      panes
      |> tabs()
      |> Enum.map_reduce(%{}, fn {tab, panes}, seen ->
        title = panes |> Enum.map(&name(&1, containers)) |> Enum.uniq() |> Enum.join(" + ")
        count = Map.get(seen, title, 0) + 1
        numbered = if count > 1, do: "#{title} (#{count})", else: title
        {%{id: tab, title: numbered, panes: panes}, Map.put(seen, title, count)}
      end)

    tabs
  end

  defp confirm(panes) do
    case Enum.count(panes, & &1.used) do
      0 -> nil
      1 -> "End this shell, and what runs in it?"
      count -> "End these #{count} shells, and what runs in them?"
    end
  end

  defp tool_class do
    "inline-flex h-11 min-w-[44px] flex-none items-center justify-center gap-2 rounded-xl px-2.5 " <>
      "text-sm font-medium text-soft hover:bg-ink/10 hover:text-ink focus-visible:-outline-offset-2 " <>
      "disabled:cursor-not-allowed disabled:opacity-40 disabled:hover:bg-transparent"
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        tabs: titled_tabs(assigns.panes, assigns.containers),
        current: current(assigns),
        can_split: can_split?(assigns)
      )

    ~H"""
    <main
      id="terminal-page"
      phx-hook="TerminalPageHook"
      class="flex h-dvh w-full flex-col overflow-hidden bg-terminal text-[15px] leading-[1.4]"
    >
      <h1 class="sr-only">Terminal</h1>
      <div :if={@tabs == []} class="mx-auto flex min-h-0 w-full max-w-2xl flex-1 flex-col px-5 py-8">
        <h2 class="text-xl font-semibold">Open a terminal</h2>
        <p class="mt-1 text-soft">
          It keeps running when you close this window, and is on your other devices too.
        </p>
        <.picker
          containers={found(@containers, @search)}
          panes={@panes}
          search={@search}
          docker_error={@docker_error}
          can_split={false}
          class="min-h-0 flex-1"
        />
      </div>
      <%= if @tabs != [] do %>
        <div class="flex flex-none items-center gap-1 border-b border-ink/15 bg-ink/5 px-2 py-1.5">
          <nav
            aria-label="Terminals"
            class="flex min-w-0 flex-1 gap-1 overflow-x-auto"
          >
            <div
              :for={tab <- @tabs}
              id={"tab-#{tab.id}"}
              class={[
                "flex flex-none items-center rounded-xl",
                if(tab.id == @tab, do: "bg-ink/20", else: "text-soft hover:bg-ink/10")
              ]}
            >
              <.link
                patch={~p"/terminal?#{[tab: tab.id]}"}
                replace
                data-tab-link
                aria-current={tab.id == @tab && "page"}
                title={tab.title}
                class="flex h-11 items-center rounded-xl pl-4 pr-1 font-medium focus-visible:-outline-offset-2"
              >
                <span class="max-w-[220px] truncate">{tab.title}</span>
              </.link>
              <button
                type="button"
                phx-click="close-tab"
                phx-value-tab={tab.id}
                data-confirm={confirm(tab.panes)}
                aria-label={"Close #{tab.title}"}
                class="flex h-11 w-9 items-center justify-center rounded-xl text-soft hover:text-ink focus-visible:-outline-offset-2"
              >
                <.icon name="hero-x-mark-mini" />
              </button>
            </div>
          </nav>
          <div class="flex flex-none items-center gap-1">
            <button
              id="terminal-new"
              type="button"
              phx-click="open-picker"
              data-shortcut="KeyK"
              title="New terminal (Alt+Shift+K)"
              class={tool_class()}
            >
              <.icon name="hero-plus" class="h-5 w-5" /><span class="sr-only sm:not-sr-only">New</span>
            </button>
            <button
              id="terminal-split"
              type="button"
              phx-click="split"
              data-shortcut="KeyD"
              disabled={!@can_split}
              title="Another shell in this container, next to this one (Alt+Shift+D)"
              class={tool_class()}
            >
              <.icon name="hero-view-columns" class="h-5 w-5" /><span class="sr-only sm:not-sr-only">Split</span>
            </button>
            <% shown = Enum.find(@tabs, &(&1.id == @tab)).panes %>
            <button
              :if={length(shown) > 1}
              id="terminal-arrange"
              type="button"
              phx-click="arrange"
              title="Change how this tab is split"
              class={[tool_class(), "hidden sm:inline-flex"]}
            >
              {if direction(shown) == :row, do: "Stack", else: "Side by side"}
            </button>
          </div>
        </div>

        <div class="relative min-h-0 flex-1">
          <%!-- Hidden ones keep their size, so they don't have to be measured again --%>
          <div
            :for={tab <- @tabs}
            id={"panes-#{tab.id}"}
            class={[
              "absolute inset-0 flex flex-col",
              direction(tab.panes) == :row && "sm:flex-row",
              tab.id != @tab && "invisible"
            ]}
          >
            <%= for {pane, index} <- Enum.with_index(tab.panes) do %>
              <% direction = direction(tab.panes) %>
              <div
                :if={index > 0}
                id={"splitter-#{pane.id}"}
                phx-hook="SplitterHook"
                role="separator"
                tabindex="0"
                aria-label="Change the size of the terminals"
                aria-orientation={if direction == :row, do: "vertical", else: "horizontal"}
                class={[
                  "relative z-10 h-[7px] flex-none cursor-row-resize touch-none bg-ink/15 hover:bg-accent-light focus-visible:bg-accent-light",
                  direction == :row && "sm:h-auto sm:w-[7px] sm:cursor-col-resize"
                ]}
              >
              </div>
              <section
                id={"pane-#{pane.id}"}
                aria-label={name(pane, @containers)}
                phx-mounted={JS.ignore_attributes("style")}
                class="group flex min-h-0 min-w-0 shrink grow-[100] basis-0 flex-col"
              >
                <div
                  :if={length(tab.panes) > 1}
                  class="flex h-9 flex-none items-center border-b border-ink/10 pl-4 pr-1 text-sm text-soft group-focus-within:bg-ink/10 group-focus-within:text-ink"
                >
                  <span class="min-w-0 flex-1 truncate font-medium">{name(pane, @containers)}</span>
                  <button
                    type="button"
                    phx-click="close-pane"
                    phx-value-id={pane.id}
                    data-confirm={confirm([pane])}
                    aria-label={"Close this terminal of #{name(pane, @containers)}"}
                    class="flex h-9 w-9 items-center justify-center hover:text-ink focus-visible:-outline-offset-2"
                  >
                    <.icon name="hero-x-mark-mini" />
                  </button>
                </div>
                <div class="min-h-0 flex-1 py-3 pl-4 pr-1">
                  <div
                    id={"terminal-#{pane.id}"}
                    phx-hook="TerminalHook"
                    phx-update="ignore"
                    data-pane
                    data-type="shell"
                    data-topic={pane.id}
                    data-container-id={pane.container_id}
                    data-tab={tab.id}
                    data-direction={direction}
                    data-active={to_string(tab.id == @tab)}
                    class="relative h-full w-full overflow-hidden"
                  >
                    <p
                      data-status
                      role="status"
                      hidden
                      class="absolute right-2 top-0 z-10 rounded-xl bg-dialog px-4 py-2 font-medium text-ink shadow-2xl ring-1 ring-ink/20"
                    >
                      Connection lost. Reconnecting…
                    </p>
                  </div>
                </div>
              </section>
            <% end %>
          </div>
        </div>
      <% end %>

      <.modal
        :if={@picker and @tabs != []}
        id="terminal-picker"
        show
        on_cancel={JS.push("close-picker")}
      >
        <h2 id="terminal-picker-title" class="pr-8 text-xl font-semibold">Go to a container</h2>
        <p id="terminal-picker-description" class="mt-1 text-soft">
          Press Enter for the first one, or use the arrows.
        </p>
        <.picker
          containers={found(@containers, @search)}
          panes={@panes}
          search={@search}
          docker_error={@docker_error}
          can_split={@can_split}
          class="h-[340px]"
        />
      </.modal>
      <.flash_group flash={@flash} />
    </main>
    """
  end

  attr :containers, :list, required: true
  attr :panes, :list, required: true
  attr :search, :string, required: true
  attr :docker_error, :boolean, required: true
  attr :can_split, :boolean, required: true
  attr :class, :string, required: true

  defp picker(assigns) do
    ~H"""
    <div data-picker class={["mt-4 flex flex-col gap-3", @class]}>
      <form id="terminal-search" phx-change="search" phx-submit="pick-first">
        <input
          id="terminal-search-text"
          type="search"
          name="search"
          value={@search}
          phx-mounted={JS.focus()}
          autocomplete="off"
          spellcheck="false"
          placeholder="Search your containers"
          aria-label="Search your containers"
          class="h-12 w-full rounded-xl border border-ink/30 bg-ink/10 px-4 text-ink placeholder:text-soft"
        />
      </form>
      <p :if={@docker_error} role="alert" class="text-warn">
        Can't reach Docker. Check that it is running and that Homeyard may use its socket.
      </p>
      <p :if={@containers == [] and !@docker_error} class="py-4 text-center text-soft">
        {if @search == "", do: "No container is running", else: "No running container matches this"}
      </p>
      <ul :if={@containers != []} class="card min-h-0 divide-y divide-ink/10 overflow-y-auto">
        <li
          :for={container <- @containers}
          id={"pick-#{container.id}"}
          class="flex items-center gap-1 pr-2 focus-within:bg-ink/10 hover:bg-ink/10"
        >
          <% open? = Enum.any?(@panes, &(&1.container_id == container.id)) %>
          <button
            type="button"
            data-pick
            phx-click="pick"
            phx-value-id={container.id}
            class="min-h-[56px] min-w-0 flex-1 px-4 py-2 text-left focus-visible:-outline-offset-2"
          >
            <span class="block font-semibold [overflow-wrap:anywhere]">
              {container.name}
              <span :if={open?} class="ml-1 text-sm font-normal text-soft">already open</span>
            </span>
            <span class="block truncate font-mono text-[12.5px] text-soft">{container.image}</span>
          </button>
          <button
            :if={open?}
            type="button"
            phx-click="new-tab"
            phx-value-id={container.id}
            aria-label={"Another terminal for #{container.name}"}
            class={tool_class()}
          >
            New tab
          </button>
          <button
            :if={@can_split}
            type="button"
            phx-click="split"
            phx-value-id={container.id}
            aria-label={"Open #{container.name} next to the current terminal"}
            class={tool_class()}
          >
            Split
          </button>
        </li>
      </ul>
    </div>
    """
  end
end
