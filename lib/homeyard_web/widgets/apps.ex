defmodule HomeyardWeb.Widgets.Apps do
  @moduledoc false
  use HomeyardWeb.Widget

  import HomeyardWeb.AppIcon
  import HomeyardWeb.ContainerLive.Components

  alias Homeyard.Containers.Container
  alias Homeyard.Home

  @impl true
  def name, do: "Apps"

  @impl true
  def size, do: :wide

  @impl true
  def editable?, do: true

  @impl true
  def render(assigns) do
    {shown, hidden} = Home.Apps.arrange(assigns.containers, assigns.apps)
    assigns = assign(assigns, shown: shown, hidden: hidden)

    ~H"""
    <div class="flex flex-col gap-12">
      <p :if={@docker_error} role="alert" class="glass px-6 py-5">
        Can't reach Docker. Check that it is running and that Homeyard may use its socket.
      </p>
      <p :if={@containers == [] and not @docker_error} class="glass px-6 py-5">
        No apps yet. Install one from the <.link
          navigate={~p"/store"}
          class="font-semibold underline"
        >store</.link>, or <.link
          navigate={~p"/welcome"}
          class="font-semibold underline"
        >let Homeyard help you start</.link>.
      </p>
      <p :if={@shown == [] and @hidden != [] and not @editing} class="glass px-6 py-5">
        All apps are hidden. They are still under <.link
          navigate={~p"/manage"}
          class="font-semibold underline"
        >Manage</.link>.
      </p>
      <div :if={!@editing and @shown != []} class={grid_class()}>
        <.app :for={container <- @shown} container={container} host={@host} />
      </div>
      <div :if={@editing} id="home-apps" phx-hook="HomeAppsHook" class={grid_class()}>
        <.edited_app :for={container <- @shown} container={container} />
      </div>
      <div :if={@editing and @hidden != []} class="flex flex-wrap items-center gap-2">
        <span class="mr-1 text-sm font-medium">Hidden</span>
        <.button
          :for={container <- @hidden}
          type="button"
          variant="secondary"
          phx-click="show-app"
          phx-value-key={Home.Apps.key(container)}
          aria-label={"Show #{container.name}"}
        >
          <.icon name="hero-plus-mini" /> {container.name}
        </.button>
      </div>
    </div>
    """
  end

  defp grid_class do
    "grid grid-cols-[repeat(auto-fit,minmax(min(150px,40%),1fr))] gap-x-5 gap-y-8 " <>
      "[text-shadow:0_1px_8px_rgb(var(--backdrop)/.65)]"
  end

  attr :container, Container, required: true

  defp edited_app(assigns) do
    assigns =
      assign(assigns,
        key: Home.Apps.key(assigns.container),
        state: Container.state(assigns.container)
      )

    ~H"""
    <div
      id={"edit-app-#{@container.id}"}
      data-app={@key}
      role="group"
      aria-label={@container.name}
      class="flex cursor-grab select-none flex-col items-center gap-3"
    >
      <.app_label container={@container} state={@state} />
      <span class="toast flex p-0.5 [text-shadow:none]">
        <.app_button app={@key} name={@container.name} direction="left" icon="hero-arrow-left-mini" />
        <.app_button
          app={@key}
          name={@container.name}
          direction="right"
          icon="hero-arrow-right-mini"
        />
        <button
          type="button"
          phx-click="hide-app"
          phx-value-key={@key}
          aria-label={"Hide #{@container.name}"}
          title="Hide"
          class={app_button_class()}
        >
          <.icon name="hero-eye-slash-mini" />
        </button>
      </span>
    </div>
    """
  end

  attr :app, :string, required: true
  attr :name, :string, required: true
  attr :direction, :string, required: true
  attr :icon, :string, required: true

  defp app_button(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="shift-app"
      phx-value-key={@app}
      phx-value-direction={@direction}
      data-direction={@direction}
      aria-label={"Move #{@name} #{@direction}"}
      title={"Move #{@direction}"}
      class={app_button_class()}
    >
      <.icon name={@icon} />
    </button>
    """
  end

  defp app_button_class,
    do: "flex h-9 w-9 items-center justify-center rounded-full hover:bg-dialog/10"

  attr :container, Container, required: true
  attr :host, :string, required: true

  defp app(assigns) do
    assigns =
      assign(assigns,
        url: app_url(assigns.container, assigns.host),
        state: Container.state(assigns.container)
      )

    ~H"""
    <a
      :if={@url}
      id={"app-#{@container.id}"}
      href={@url}
      target="_blank"
      rel="noopener"
      class="app flex flex-col items-center gap-3"
    >
      <.app_label container={@container} state={@state} />
    </a>
    <button
      :if={!@url}
      id={"app-#{@container.id}"}
      type="button"
      phx-click="notice"
      phx-value-id={@container.id}
      class="app flex flex-col items-center gap-3"
    >
      <.app_label container={@container} state={@state} />
    </button>
    """
  end

  defp app_label(assigns) do
    ~H"""
    <.app_icon
      name={@container.name}
      image={@container.image}
      logo={Container.logo(@container)}
      dimmed={@state in [:stopped, :busy]}
      alert={Container.problem(@container) != nil}
    />
    <span class="max-w-full text-center font-medium [overflow-wrap:anywhere]">
      {@container.name}
      <span :if={@state in [:stopped, :busy]}>({String.downcase(status_label(@container))})</span>
    </span>
    """
  end
end
