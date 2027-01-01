defmodule HostWeb.HttpsSettings do
  @moduledoc """
  The part of the settings that opens Host on a domain of the user, with HTTPS.
  """
  use HostWeb, :live_component

  alias Host.Https
  alias Host.Https.Network
  alias Host.Https.Provider

  # Also runs when the page heard that something changed
  @impl true
  def update(assigns, socket) do
    socket = assign(socket, :id, assigns.id)
    https = Https.get()

    socket =
      if socket.assigns[:params],
        do: socket,
        else:
          assign(socket,
            params: params(https),
            addresses: Network.addresses(),
            editing: false,
            error: nil
          )

    {:ok,
     assign(socket,
       https: https,
       status: Https.status(),
       valid_until: https && Https.valid_until(https)
     )}
  end

  defp params(nil),
    do: %{"name" => "", "provider" => "cloudflare", "code" => "", "port" => free_port()}

  defp params(https) do
    known? = Provider.get(https.provider) != nil

    %{
      "name" => https.name,
      "provider" => if(known?, do: https.provider, else: "other"),
      "code" => if(known?, do: "", else: https.provider),
      "port" => to_string(https.port)
    }
  end

  # Without the right to use 443, or when another program has it
  defp free_port do
    case :gen_tcp.listen(443, ip: {127, 0, 0, 1}) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        "443"

      {:error, _reason} ->
        "5443"
    end
  end

  # Keys aren't kept here, so they are never sent back to a browser
  @impl true
  def handle_event("change", params, socket), do: {:noreply, put_params(socket, params)}

  def handle_event("turn-on", params, socket) do
    socket = put_params(socket, params)

    case Https.turn_on(params) do
      :ok ->
        {:noreply,
         assign(socket, error: nil, editing: false, https: Https.get(), status: Https.status())}

      {:error, message} ->
        {:noreply, assign(socket, :error, message)}
    end
  end

  def handle_event("turn-off", _params, socket) do
    case Https.turn_off() do
      :ok ->
        {:noreply,
         assign(socket, https: nil, status: Https.status(), error: nil, params: params(nil))}

      {:error, message} ->
        {:noreply, assign(socket, :error, message)}
    end
  end

  def handle_event("retry", _params, socket) do
    Https.retry()
    {:noreply, assign(socket, :status, Https.status())}
  end

  def handle_event("edit", _params, socket),
    do:
      {:noreply, assign(socket, editing: true, params: params(socket.assigns.https), error: nil)}

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, editing: false, error: nil)}

  defp put_params(socket, params),
    do:
      update(
        socket,
        :params,
        &Map.merge(&1, Map.take(params, ["name", "provider", "code", "port"]))
      )

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :provider, Provider.get(assigns.params["provider"]))

    ~H"""
    <div id={@id} class="max-w-[640px]">
      <div :if={@https && !@editing} id="https-status" class="card px-5 py-4">
        <p class="text-lg font-semibold [overflow-wrap:anywhere]">
          <a :if={@status.running} href={Https.url(@https)} class="underline">{Https.url(@https)}</a>
          <span :if={!@status.running}>{Https.url(@https)}</span>
        </p>
        <p role="status" class="mt-1">
          <%= cond do %>
            <% @status.step == :checking -> %>
              Looking up the name…
            <% @status.step == :certificate -> %>
              Getting a certificate from Let's Encrypt. This can take a few minutes…
            <% @status.running -> %>
              <span class="text-ok">Host is open there</span>
            <% true -> %>
              <span class="text-warn">Host isn't open there</span>
          <% end %>
        </p>
        <p :if={@status.error} role="alert" class="mt-2 text-warn [overflow-wrap:anywhere]">
          {@status.error}
        </p>
        <p :if={@valid_until} class="mt-1 text-sm text-soft">
          The certificate is valid until {Calendar.strftime(@valid_until, "%Y-%m-%d")}. Host renews
          it before that.
        </p>
        <div class="mt-4 flex flex-wrap gap-2">
          <.button
            :if={@status.error && !@status.step}
            type="button"
            phx-click="retry"
            phx-target={@myself}
          >
            Try again
          </.button>
          <.button
            type="button"
            variant="secondary"
            phx-click="edit"
            phx-target={@myself}
            disabled={@status.step != nil}
          >
            Change
          </.button>
          <.button
            type="button"
            variant="secondary"
            phx-click="turn-off"
            phx-target={@myself}
            data-confirm={"Turn off #{Https.url(@https)}? Host stays open on its other address."}
          >
            Turn off
          </.button>
        </div>
      </div>

      <form
        :if={!@https || @editing}
        id="https-form"
        phx-change="change"
        phx-submit="turn-on"
        phx-target={@myself}
        autocomplete="off"
        class="flex flex-col gap-4"
      >
        <div class="card px-5 py-4">
          <label for="https-name" class="mb-1 block font-semibold">1. Choose a name</label>
          <input
            type="text"
            id="https-name"
            name="name"
            value={@params["name"]}
            required
            placeholder="host.example.com"
            autocapitalize="off"
            spellcheck="false"
            phx-debounce="300"
            class={input_class()}
          />
          <p class="mt-1 text-sm text-soft">
            One of a domain that you own. Certificates are listed publicly, so others can find the
            name, but not open it.
          </p>
        </div>

        <div class="card px-5 py-4">
          <h3 class="font-semibold">2. Point it to this machine</h3>
          <p class="mt-1 text-soft">Add this record where the DNS of your domain is managed:</p>
          <dl id="https-record" class="mt-2 grid grid-cols-[auto_1fr] gap-x-5 gap-y-1">
            <dt class="text-soft">Type</dt>
            <dd class="font-mono text-sm leading-6">A</dd>
            <dt class="text-soft">Name</dt>
            <dd class="font-mono text-sm leading-6 [overflow-wrap:anywhere]">
              {if @params["name"] == "", do: "host.example.com", else: @params["name"]}
            </dd>
            <dt class="text-soft">Address</dt>
            <dd class="text-sm leading-6">
              <span :if={@addresses == []}>The one of this machine in your network</span>
              <span :for={{ip, index} <- Enum.with_index(@addresses)} class="block">
                <span :if={index > 0} class="text-soft">or</span>
                <span class="font-mono">{Network.format(ip)}</span>
                <span :if={Network.tailscale?(ip)} class="text-soft">
                  for your devices with Tailscale, also away from home
                </span>
              </span>
            </dd>
          </dl>
          <p class="mt-2 text-sm text-soft">
            Let your router always give this machine the same address.
            <span :if={@params["provider"] == "cloudflare"}>
              In Cloudflare, set the record to "DNS only".
            </span>
          </p>
        </div>

        <div class="card flex flex-col gap-3 px-5 py-4">
          <div>
            <label for="https-provider" class="mb-1 block font-semibold">
              3. Let Host prove that the domain is yours
            </label>
            <select id="https-provider" name="provider" class={input_class()}>
              {Phoenix.HTML.Form.options_for_select(
                Enum.map(Provider.list(), &{&1.name, &1.id}) ++ [{"Another one", "other"}],
                @params["provider"]
              )}
            </select>
            <p class="mt-1 text-sm text-soft">
              The company that manages the DNS of your domain. With a key for it, Host adds a
              record for a moment, and Let's Encrypt then gives it a free certificate.
            </p>
          </div>
          <p :if={@provider && (@provider.help || @provider.url)} class="text-sm">
            {@provider.help}
            <a
              :if={@provider.url}
              href={@provider.url}
              target="_blank"
              rel="noopener"
              class="underline"
            >
              Make a key at {@provider.name}
            </a>
          </p>
          <div :for={{variable, label} <- (@provider && @provider.fields) || []}>
            <label for={"https-#{variable}"} class="mb-1 block font-medium">{label}</label>
            <input
              type="password"
              id={"https-#{variable}"}
              name={"variables[#{variable}]"}
              placeholder={if @https && @https.provider == @provider.id, do: "Saved"}
              autocomplete="new-password"
              phx-debounce="blur"
              class={input_class()}
            />
          </div>
          <div :if={!@provider}>
            <label for="https-code" class="mb-1 block font-medium">Code of the provider</label>
            <input
              type="text"
              id="https-code"
              name="code"
              value={@params["code"]}
              autocapitalize="off"
              spellcheck="false"
              class={input_class()}
            />
            <label for="https-variables" class="mb-1 mt-3 block font-medium">Variables</label>
            <textarea
              id="https-variables"
              name="variables[other]"
              rows="3"
              phx-update="ignore"
              spellcheck="false"
              placeholder="NAME=value"
              class={[input_class(), "font-mono text-sm"]}
            ></textarea>
            <p class="mt-1 text-sm text-soft">
              Both are in <a
                href="https://go-acme.github.io/lego/dns/"
                target="_blank"
                rel="noopener"
                class="underline"
              >the list of lego</a>, the program that Host uses for this.
            </p>
          </div>
        </div>

        <div class="card px-5 py-4">
          <label for="https-port" class="mb-1 block font-semibold">Port</label>
          <input
            type="text"
            inputmode="numeric"
            id="https-port"
            name="port"
            value={@params["port"]}
            maxlength="5"
            class={[input_class(), "max-w-[110px]"]}
          />
          <p class="mt-1 text-sm text-soft">
            With 443, the address needs no number behind it. Another program can already use that
            one.
          </p>
        </div>

        <p class="text-warn">
          Everyone in the network that the name leads to can then open Host. It has no login, so they
          control this machine.
        </p>
        <p :if={@error} role="alert" class="text-warn [overflow-wrap:anywhere]">{@error}</p>
        <div class="flex flex-wrap gap-2">
          <.button type="submit">Turn on HTTPS</.button>
          <.button
            :if={@editing}
            type="button"
            variant="secondary"
            phx-click="cancel"
            phx-target={@myself}
          >
            Cancel
          </.button>
        </div>
      </form>

      <p class="mt-4 text-soft">
        Host also stays at the address that you use now. Your apps open on the same name with their
        own port, and without HTTPS for now.
      </p>
    </div>
    """
  end

  defp input_class,
    do: "min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink placeholder:text-soft"
end
