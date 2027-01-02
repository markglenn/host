defmodule HomeyardWeb.FilesFolder do
  @moduledoc """
  Asks where the files of the user live, and makes the standard folders there.

  The page gives the folder that is `chosen` now, if there is one. With `page?`, the
  question is the title of the page. Sends `{:files_chosen, path}` to the page.
  """
  use HomeyardWeb, :live_component

  alias Homeyard.Folders

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(id: assigns.id, chosen: assigns.chosen, page?: assigns[:page?] == true)
     |> assign_new(:path, fn -> assigns.chosen || Folders.suggested_files() || "" end)
     |> assign_new(:error, fn -> nil end)}
  end

  @impl true
  def handle_event("choose", %{"path" => path}, socket) do
    case Folders.put_files(path) do
      {:ok, path} ->
        send(self(), {:files_chosen, path})
        {:noreply, assign(socket, path: path, error: nil)}

      {:error, message} ->
        {:noreply, assign(socket, path: path, error: message)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <h1 :if={@page?} class="text-[26px] font-semibold leading-tight">
        Where should your files live?
      </h1>
      <h3 :if={!@page?} class="font-semibold">Where should your files live?</h3>
      <p class="mt-1 max-w-[70ch] text-soft">
        Homeyard makes the folders {standard_names()} there, and fills them in when you install an app
        that uses them. Folders that you have already are used as they are.
      </p>
      <form phx-submit="choose" phx-target={@myself} class="mt-3 flex flex-wrap gap-2">
        <input
          type="text"
          id={"#{@id}-path"}
          name="path"
          value={@path}
          required
          placeholder="A folder, such as /mnt/disk/Files"
          aria-label="Folder for your files"
          aria-describedby={@error && "#{@id}-error"}
          autocomplete="off"
          autocapitalize="off"
          spellcheck="false"
          class="min-h-[44px] min-w-0 flex-[1_1_220px] rounded-xl border-ink/30 bg-field font-mono text-sm text-ink placeholder:text-soft"
        />
        <.button type="submit">{if @chosen, do: "Change", else: "Use this folder"}</.button>
      </form>
      <p :if={@error} id={"#{@id}-error"} role="alert" class="mt-3 text-warn">{@error}</p>
    </div>
    """
  end

  defp standard_names do
    {names, [last]} = Folders.standard_names() |> Enum.split(-1)
    Enum.join(names, ", ") <> " and " <> last
  end
end
