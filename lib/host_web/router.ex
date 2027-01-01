defmodule HostWeb.Router do
  use HostWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {HostWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug HostWeb.Theme
  end

  pipeline :logged_in do
    plug HostWeb.Auth
  end

  pipeline :image do
    plug :fetch_session
  end

  scope "/", HostWeb do
    pipe_through :browser

    get "/login", LoginController, :show
    post "/login", LoginController, :create
    delete "/login", LoginController, :delete
    post "/login/passkey", LoginController, :passkey
  end

  scope "/", HostWeb do
    pipe_through [:browser, :logged_in]

    live_session :default, on_mount: [HostWeb.Auth, HostWeb.Theme] do
      live "/", HomeLive, :index

      live "/store", StoreLive.Index, :index
      live "/store/new", StoreLive.Compose, :new
      live "/store/adopt", StoreLive.Adopt, :adopt
      live "/store/:id", StoreLive.Index, :show
      live "/store/:id/files", StoreLive.Files, :edit
      live "/store/:id/edit", StoreLive.Compose, :edit

      live "/manage", ContainerLive.Index, :index
      live "/manage/:id", ContainerLive.Index, :show
      live "/manage/:id/logs", ContainerLive.Logs, :show
      live "/terminal", TerminalLive, :index

      live "/settings", SettingsLive, :index
      live "/settings/:section", SettingsLive, :show
    end
  end

  scope "/", HostWeb do
    pipe_through [:image, :logged_in]

    get "/catalog/:id/:file", CatalogController, :screenshot
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:host, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through [:browser, :logged_in]

      live_dashboard "/dashboard", metrics: HostWeb.Telemetry, on_mount: [HostWeb.Auth]
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
