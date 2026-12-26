import { Terminal } from '@xterm/xterm';
import { FitAddon } from "@xterm/addon-fit";
import { Hook, makeHook } from '../../vendor/phoenix_typed_hook';
import { Channel, Socket } from 'phoenix';

class TerminalHook extends Hook {
  terminal?: Terminal;
  channel?: Channel;

  mounted() {
    // Connect to the terminal channel
    this.channel = window.userSocket.channel(`terminal:${this.el.dataset.type}:${this.el.dataset.topic}`, {
      container_id: this.el.dataset.containerId
    });

    this.channel.join()
      .receive("ok", resp => {
        console.log("Joined successfully", resp);

        // This also runs after a reconnect, when the server sends the logs again
        if (this.el.dataset.type === "logs") {
          this.terminal?.reset();
        }
      })
      .receive("error", resp => { console.log("Unable to join", resp) });

    this.terminal = new Terminal({
      convertEol: true
    });

    const fitAddon = new FitAddon();

    this.terminal.loadAddon(fitAddon);
    this.terminal.open(this.el);

    fitAddon.fit();

    if (this.el.dataset.type === "shell") {
      this.terminal.onData(data => this.channel?.push("write", { data }));
    }

    this.channel.on("read", (content: ArrayBuffer) => this.terminal?.write(new Uint8Array(content)));
    this.channel.on("closed", () => window.close());

    this.terminal.focus();

    // On cmd + k clear the terminal
    this.terminal.attachCustomKeyEventHandler(e => {
      if (e.key === 'k' && e.metaKey) {
        this.terminal?.clear();
        return false;
      }
      return true;
    });

    const observer = new ResizeObserver(() => fitAddon.fit());
    observer.observe(this.el);
  }

  destroyed() {
    this.channel?.leave();
    this.terminal?.dispose();
  }
}

export default makeHook(TerminalHook);