defmodule HomeyardWeb.StoreLive.FolderPicker do
  @moduledoc """
  A dialog to pick a folder on this machine.

  Sends `{:folder_picked, target, path}` to the page, which gets a
  `close-picker` event when the dialog is closed.
  """
  use HomeyardWeb, :live_component

  alias Homeyard.Folders

  @impl true
  def update(assigns, socket) do
    socket =
      assign(socket,
        id: assigns.id,
        target: assigns.target,
        label: assigns[:label] || assigns.target,
        error: nil
      )

    # Starts at the folder that is connected now, unless that is gone
    with {:error, _} <- open(socket, assigns.path),
         {:error, message} <- open(socket, nil) do
      listing = %{path: nil, parent: nil, usable: false, folders: []}
      {:ok, assign(socket, listing: listing, error: message)}
    end
  end

  @impl true
  def handle_event("open", params, socket) do
    case open(socket, params["path"]) do
      {:ok, socket} -> {:noreply, socket}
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
    with {:ok, listing} <- Folders.list(path),
         do: {:ok, assign(socket, listing: listing, error: nil)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <.modal id={@id} show on_cancel={JS.push("close-picker")}>
        <h2 id={"#{@id}-title"} class="pr-8 text-xl font-semibold">
          Pick a folder for <span class="font-mono text-lg [overflow-wrap:anywhere]">{@label}</span>
        </h2>
        <p id={"#{@id}-description"} class="mt-1 text-soft [overflow-wrap:anywhere]">
          {@listing.path || "Where is it?"}
        </p>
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
          <li :if={@listing.folders == []} class="px-4 py-3 text-soft">No folders in here</li>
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
          :if={@listing.path}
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
          <.button type="button" phx-click="use" phx-target={@myself} disabled={!@listing.usable}>
            Use this folder
          </.button>
        </div>
      </.modal>
    </div>
    """
  end
end
