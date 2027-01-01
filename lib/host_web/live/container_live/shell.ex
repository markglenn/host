defmodule HostWeb.ContainerLive.Shell do
  use HostWeb, :live_view

  alias Host.Containers
  alias Host.Containers.Container

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket, layout: false}
  end

  @impl true
  # The address has the shell, so it is still there when the page is reloaded
  def handle_params(%{"id" => id} = params, _, socket) when not is_map_key(params, "session") do
    session = Ecto.UUID.generate()

    {:noreply,
     push_patch(socket, to: ~p"/manage/#{id}/shell?#{[session: session]}", replace: true)}
  end

  def handle_params(%{"id" => id, "session" => session}, _, socket) do
    container = Containers.get_container!(id)

    {:noreply,
     socket
     |> assign(:page_title, page_title(container))
     |> assign(:container, container)
     |> assign(:session, session)}
  end

  defp page_title(%Container{name: name}), do: "#{name} Terminal"

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-screen p-4 box-border flex bg-terminal">
      <div
        id="terminal-emulator-container"
        data-container-id={@container.id}
        data-topic={@session}
        data-type="shell"
        phx-hook="TerminalHook"
        phx-update="ignore"
        class="relative flex w-full"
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
    """
  end
end
