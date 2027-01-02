defmodule HomeyardWeb.StoreLive.FolderPicker do
  @moduledoc """
  A dialog to pick a folder on this machine.

  Sends `{:folder_picked, target, path}` to the page, which gets a
  `close-picker` event when the dialog is closed.

  Folders are in the places that were chosen for them. Others can be added from here.
  With `places_only`, the dialog only picks a place, and sends `{:place_picked, path}`.
  """
  use HomeyardWeb, :live_component

  alias Homeyard.Folders

  @impl true
  def update(%{places_only: true} = assigns, socket) do
    {:ok,
     socket
     |> assign(id: assigns.id, target: nil, label: nil, places_only: true)
     |> browse(assigns.path)}
  end

  def update(assigns, socket) do
    socket =
      assign(socket,
        id: assigns.id,
        target: assigns.target,
        label: assigns[:label] || assigns.target,
        places_only: false,
        adding: false,
        error: nil
      )

    # Starts at the folder that is connected now, unless that is gone
    with {:error, _} <- open(socket, assigns.path),
         {:error, message} <- open(socket, nil) do
      {:ok, assign(socket, listing: nothing(), error: message)}
    end
  end

  @impl true
  def handle_event("open", params, socket) do
    case open(socket, params["path"]) do
      {:ok, socket} -> {:noreply, socket}
      {:error, message} -> {:noreply, assign(socket, :error, message)}
    end
  end

  def handle_event("browse", _params, socket), do: {:noreply, browse(socket)}

  def handle_event("stop-adding", _params, socket) do
    socket = assign(socket, :adding, false)

    case open(socket, nil) do
      {:ok, socket} -> {:noreply, socket}
      {:error, message} -> {:noreply, assign(socket, listing: nothing(), error: message)}
    end
  end

  # The page adds it
  def handle_event("add-place", _params, %{assigns: %{places_only: true}} = socket) do
    if socket.assigns.listing.usable,
      do: send(self(), {:place_picked, socket.assigns.listing.path})

    {:noreply, socket}
  end

  def handle_event("add-place", _params, socket) do
    with {:ok, path} <- Folders.add_place(socket.assigns.listing.path || ""),
         {:ok, socket} <- socket |> assign(:adding, false) |> open(path) do
      {:noreply, socket}
    else
      {:error, message} -> {:noreply, assign(socket, :error, message)}
    end
  end

  def handle_event("create", %{"name" => name}, socket) do
    with {:ok, path} <- Folders.create(socket.assigns.listing.path, name),
         {:ok, socket} <- open(socket, path) do
      {:noreply, socket}
    else
      {:error, message} -> {:noreply, assign(socket, :error, message)}
    end
  end

  def handle_event("use", _params, socket) do
    case Folders.validate(socket.assigns.listing.path) do
      {:ok, path} ->
        send(self(), {:folder_picked, socket.assigns.target, path})
        {:noreply, socket}

      {:error, message} ->
        {:noreply, assign(socket, :error, message)}
    end
  end

  defp open(socket, path) do
    list = if socket.assigns.adding, do: &Folders.browse/1, else: &Folders.list/1

    with {:ok, listing} <- list.(path),
         do: {:ok, assign(socket, listing: listing, error: nil)}
  end

  # Starts at the top when there is no such folder
  defp browse(socket, path \\ nil) do
    socket = assign(socket, :adding, true)

    with {:error, _} <- open(socket, path),
         {:error, message} <- open(socket, nil) do
      assign(socket, listing: nothing(), error: message)
    else
      {:ok, socket} -> socket
    end
  end

  defp nothing, do: %{path: nil, parent: nil, usable: false, folders: []}

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <.modal id={@id} show on_cancel={JS.push("close-picker")}>
        <h2 id={"#{@id}-title"} class="pr-8 text-xl font-semibold">
          <span :if={@adding}>{if @places_only, do: "Pick a place", else: "Add a place"}</span>
          <span :if={!@adding}>
            Pick a folder for <span class="font-mono text-lg [overflow-wrap:anywhere]">{@label}</span>
          </span>
        </h2>
        <div id={"#{@id}-description"} class="mt-1">
          <p class="text-soft">
            {if @adding, do: "Where do you keep files for your apps?", else: "Where is it?"}
          </p>
          <p
            :if={@listing.path || (@adding && !@error)}
            id={"#{@id}-path"}
            class="mt-2 font-mono text-sm [overflow-wrap:anywhere]"
          >
            {@listing.path || "/"}
          </p>
        </div>
        <p :if={@error} role="alert" class="mt-3 text-warn">{@error}</p>

        <ul class="card mt-4 h-[300px] divide-y divide-ink/10 overflow-y-auto">
          <li :if={@listing.path}>
            <button
              type="button"
              phx-click="open"
              phx-value-path={@listing.parent}
              phx-target={@myself}
              class="flex min-h-[48px] w-full items-center gap-3 px-4 text-left text-soft hover:bg-ink/10"
            >
              <.icon name="hero-arrow-uturn-left-mini" /> Back
            </button>
          </li>
          <li :if={@listing.folders == [] and !@error} class="px-4 py-3 text-soft">
            {if @listing.path || @adding,
              do: "No folders in here",
              else: "You haven't chosen any places yet. Add the folder or disk that has your files."}
          </li>
          <li :for={folder <- @listing.folders}>
            <button
              type="button"
              phx-click="open"
              phx-value-path={folder.path}
              phx-target={@myself}
              class="flex min-h-[48px] w-full items-center gap-3 px-4 text-left hover:bg-ink/10"
            >
              <.icon name="hero-folder-mini" class="flex-none text-accent-light" />
              <span class="min-w-0 [overflow-wrap:anywhere]">{folder.name}</span>
            </button>
          </li>
        </ul>

        <form
          :if={@listing.path && !@adding}
          id={"#{@id}-create-#{:erlang.phash2(@listing.path)}"}
          phx-submit="create"
          phx-target={@myself}
          class="mt-4 flex gap-2"
        >
          <input
            type="text"
            name="name"
            required
            placeholder="New folder"
            aria-label="Name of a new folder"
            autocomplete="off"
            class="min-h-[44px] min-w-0 flex-1 rounded-xl border-ink/30 bg-ink/10 text-ink placeholder:text-soft"
          />
          <.button type="submit" variant="secondary">Create</.button>
        </form>

        <div class="mt-6 flex flex-wrap justify-end gap-2">
          <.button type="button" variant="secondary" phx-click="close-picker">Cancel</.button>
          <.button
            :if={@adding && !@places_only}
            type="button"
            variant="secondary"
            phx-click="stop-adding"
            phx-target={@myself}
          >
            Back to your places
          </.button>
          <.button
            :if={!@adding && !@listing.path && !@error}
            type="button"
            variant="secondary"
            phx-click="browse"
            phx-target={@myself}
          >
            Add a place
          </.button>
          <.button
            :if={@adding}
            type="button"
            phx-click="add-place"
            phx-target={@myself}
            disabled={!@listing.usable}
          >
            {if @places_only, do: "Use this folder", else: "Add this place"}
          </.button>
          <.button
            :if={!@adding}
            type="button"
            phx-click="use"
            phx-target={@myself}
            disabled={!@listing.usable}
          >
            Use this folder
          </.button>
        </div>
      </.modal>
    </div>
    """
  end
end
