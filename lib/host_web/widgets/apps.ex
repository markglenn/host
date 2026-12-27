defmodule HostWeb.Widgets.Apps do
  @moduledoc false
  use HostWeb.Widget

  import HostWeb.AppIcon
  import HostWeb.ContainerLive.Components

  alias Host.Containers.Container

  @impl true
  def name, do: "Apps"

  @impl true
  def size, do: :wide

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col gap-12">
      <p :if={@docker_error} role="alert" class="glass px-6 py-5">
        Can't reach Docker. Check that it is running and that Host may use its socket.
      </p>
      <p :if={@containers == [] and not @docker_error} class="glass px-6 py-5">
        No apps yet. Install one from the <.link
          navigate={~p"/store"}
          class="font-semibold underline"
        >store</.link>.
      </p>
      <div class="grid grid-cols-[repeat(auto-fit,minmax(min(150px,40%),1fr))] gap-x-5 gap-y-8 [text-shadow:0_1px_8px_rgb(var(--backdrop)/.65)]">
        <.app
          :for={container <- @containers}
          :if={not Container.helper?(container)}
          container={container}
          host={@host}
        />
      </div>
    </div>
    """
  end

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
