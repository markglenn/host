defmodule HomeyardWeb.StoreLive.Files do
  @moduledoc """
  Edits the files of an adopted app, where they are.
  """
  use HomeyardWeb, :live_view

  alias Homeyard.Apps
  alias Homeyard.Apps.Adopted

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: Apps.subscribe()

    case Enum.find(Apps.list_adopted(), &(&1.id == id)) do
      nil ->
        {:ok, push_navigate(socket, to: ~p"/store")}

      app ->
        {files, error} =
          case Adopted.read_files(app) do
            {:ok, files} -> {files, nil}
            {:error, message} -> {[], message}
          end

        {:ok,
         assign(socket,
           active_tab: :manage,
           page_title: "Edit #{app.name}",
           app: app,
           # As they were when this page was opened
           previous: files,
           files: files,
           error: error,
           operation: Apps.list_operations()[id]
         )}
    end
  end

  @impl true
  def handle_event("change", params, socket), do: {:noreply, change(socket, params)}

  def handle_event("save", params, socket) do
    socket = change(socket, params)
    %{app: app, files: files, previous: previous} = socket.assigns

    case Adopted.change(app.id, files, previous) do
      :ok -> {:noreply, assign(socket, :error, nil)}
      {:error, message} -> {:noreply, assign(socket, :error, message)}
    end
  end

  defp change(socket, params) do
    texts = params["text"] || %{}

    update(socket, :files, fn files ->
      for {file, index} <- Enum.with_index(files),
          do: %{file | text: texts["#{index}"] || file.text}
    end)
  end

  @impl true
  def handle_info({:app_progress, id, progress}, %{assigns: %{app: %{id: id}}} = socket),
    do: {:noreply, assign(socket, :operation, progress)}

  def handle_info({:app_finished, id, _action, result}, %{assigns: %{app: %{id: id}}} = socket) do
    case result do
      :ok -> {:noreply, push_navigate(socket, to: ~p"/manage/#{id}")}
      {:error, message} -> {:noreply, assign(socket, operation: nil, error: message)}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <main class="panel flex w-full max-w-[900px] flex-col gap-5 px-5 py-6 sm:px-7">
      <.link
        navigate={~p"/manage/#{@app.id}"}
        class="inline-flex min-h-[44px] items-center gap-1 self-start text-soft"
      >
        <.icon name="hero-chevron-left-mini" /> {@app.name}
      </.link>
      <div>
        <h1 class="text-[30px] font-semibold leading-tight tracking-[-0.01em]">{@page_title}</h1>
        <p class="mt-1 max-w-[70ch] text-soft">
          Saving changes the files themselves, downloads the newest images and restarts what changed.
          If it doesn't start, Homeyard puts the files back. It can't undo what a new version did to its data.
        </p>
      </div>

      <form
        id="files-form"
        phx-change="change"
        phx-submit="save"
        autocomplete="off"
        class="flex flex-col gap-4"
      >
        <div :for={{file, index} <- Enum.with_index(@files)}>
          <label
            for={"file-#{index}"}
            class="mb-1 block font-mono text-sm [overflow-wrap:anywhere]"
          >
            {file.path}
          </label>
          <textarea
            id={"file-#{index}"}
            name={"text[#{index}]"}
            rows={file.text |> String.split("\n") |> length() |> max(4) |> min(24)}
            phx-debounce="300"
            spellcheck="false"
            autocapitalize="off"
            disabled={@operation != nil}
            class="w-full whitespace-pre rounded-xl border-ink/30 bg-field font-mono text-sm text-ink"
          >{Phoenix.HTML.Form.normalize_value("textarea", file.text)}</textarea>
        </div>

        <div :if={@error} role="alert" class="card px-5 py-4">
          <p class="font-medium text-warn">This isn't saved</p>
          <p class="mt-1 whitespace-pre-line [overflow-wrap:anywhere]">{@error}</p>
        </div>

        <.button
          :if={!@operation && @files != []}
          type="submit"
          class="self-start"
          phx-disable-with="Saving…"
        >
          Save and restart
        </.button>
      </form>

      <div :if={@operation} role="status" class="card px-5 py-4">
        <p class="font-medium">{HomeyardWeb.StoreLive.Index.progress_text(@operation)}</p>
        <div class="mt-3 h-2 overflow-hidden rounded-full bg-ink/20">
          <div
            class={["h-full rounded-full bg-ok", !@operation.percent && "animate-pulse"]}
            style={"width: #{@operation.percent || 100}%"}
          />
        </div>
      </div>
    </main>
    """
  end
end
