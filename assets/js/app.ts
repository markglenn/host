// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"

// Import hooks for LiveView components.
import TerminalHook from "./hooks/terminal"
import { SplitterHook, TerminalPageHook } from "./hooks/terminal_page"
import TerminalWindowHook from "./hooks/terminal_window"
import PopoutHook from "./hooks/popout"
import ClockHook from "./hooks/clock"
import HomeAreaHook from "./hooks/home_area"
import HomeAppsHook from "./hooks/home_apps"
import LocalTimeHook from "./hooks/local_time"
import PasskeyHook from "./hooks/passkey"
import { setUpPasskeyLogin } from "./passkeys"

// Establish Phoenix Socket and LiveView configuration.
import { Socket } from "phoenix"
import { LiveSocket } from "phoenix_live_view"
import topbar from "../vendor/topbar"
import UserSocket from "./user_socket";

declare global {
  interface Window {
    liveSocket: LiveSocket,
    userSocket: Socket,
    userToken: string
  }
}

let csrfToken = document.querySelector("meta[name='csrf-token']")?.getAttribute("content");
let liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: { _csrf_token: csrfToken },
  hooks: {
    TerminalHook,
    TerminalPageHook,
    TerminalWindowHook,
    SplitterHook,
    PopoutHook,
    ClockHook,
    HomeAreaHook,
    HomeAppsHook,
    LocalTimeHook,
    PasskeyHook
  }
});

// Show progress bar on live navigation and form submits
const styleTopbar = () => {
  const color = getComputedStyle(document.documentElement).getPropertyValue("--accent-light");
  topbar.config({ barColors: { 0: `rgb(${color})` }, shadowColor: "rgba(0, 0, 0, .3)" });
};
styleTopbar();

// Every open page changes when a theme is chosen
window.addEventListener("phx:theme", event => {
  document.getElementById("theme")!.textContent = (event as CustomEvent<{ css: string }>).detail.css;
  styleTopbar();
});

window.addEventListener("phx:page-loading-start", _info => topbar.show(300));
window.addEventListener("phx:page-loading-stop", _info => topbar.hide());

setUpPasskeyLogin(csrfToken ?? "");

// connect if there are any LiveViews on the page
liveSocket.connect();

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket;
window.userSocket = UserSocket;

window.addEventListener("phx:close-window", _ => window.close());
window.addEventListener("phx:history-back", _ => history.back());
