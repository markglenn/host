defmodule HomeyardWeb.StoreLive.Adopt do
  @moduledoc """
  Lists the Compose projects that were started without Homeyard, to manage them.
  """
  use HomeyardWeb, :live_view

  alias Homeyard.Apps.Adopted
  alias HomeyardWeb.ContainerLive.Actions

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Actions.subscribe()

    {:ok,
     socket
     |> assign(active_tab: :store, page_title: "Adopt apps", errors: %{})
     |> Actions.load()
     |> load_projects()}
  end

  @impl true
  def handle_event("adopt", %{"project" => project}, socket) do
    case Adopted.adopt(project) do
      {:ok, id} -> {:noreply, push_navigate(socket, to: ~p"/manage/#{id}")}
      {:error, message} -> {:noreply, update(socket, :errors, &Map.put(&1, project, message))}
    end
  end

  @impl true
  def handle_info(:containers_refresh, socket),
    do: {:noreply, socket |> Actions.load() |> load_projects()}

  def handle_info(_message, socket), do: {:noreply, socket}

  defp load_projects(socket),
    do: assign(socket, :projects, Adopted.list_projects(socket.assigns.containers))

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
        <h1 class="text-[30px] font-semibold leading-tight tracking-[-0.01em]">Adopt apps</h1>
        <p class="mt-1 max-w-[70ch] text-soft">
          These run with Docker Compose, but weren't installed by Homeyard. Adopt one to update it and
          edit its files here. Its files stay where they are, and nothing restarts.
        </p>
      </div>
      <p :if={@docker_error} role="alert" class="card px-5 py-4 text-warn">
        Can't reach Docker. Check that it is running and that Homeyard may use its socket.
      </p>
      <p :if={@projects == [] and !@docker_error} class="text-soft">
        There are no other Compose apps on this machine.
      </p>
      <section
        :for={project <- @projects}
        id={"project-#{project.name}"}
        class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
      >
        <div class="min-w-0 flex-[1_1_300px]">
          <h2 class="font-semibold">{project.name}</h2>
          <p :if={project.dir} class="font-mono text-sm text-soft [overflow-wrap:anywhere]">
            {project.dir}
          </p>
          <p class="mt-1 text-sm">
            <span :for={service <- project.services} class="mr-3 inline-block">
              {service.name}
              <span class="font-mono text-soft [overflow-wrap:anywhere]">{service.image}</span>
            </span>
          </p>
          <p
            :if={problem = @errors[project.name] || project.problem}
            class="mt-1 text-sm text-warn [overflow-wrap:anywhere]"
          >
            {problem}
          </p>
        </div>
        <.button
          :if={!project.problem}
          type="button"
          phx-click="adopt"
          phx-value-project={project.name}
          aria-label={"Adopt #{project.name}"}
        >
          Adopt
        </.button>
      </section>
    </main>
    """
  end
end
