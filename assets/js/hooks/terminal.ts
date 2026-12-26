import { Terminal } from '@xterm/xterm';
import { FitAddon } from "@xterm/addon-fit";
import { Hook, makeHook } from '../../vendor/phoenix_typed_hook';
import { Channel, Socket } from 'phoenix';

class TerminalHook extends Hook {
  terminal?: Terminal;
  channel?: Channel;
  observer?: ResizeObserver;

  mounted() {
    // An embedded terminal is part of a page, instead of having its own window
    const embedded = 'embedded' in this.el.dataset;
    const readOnly = this.el.dataset.type === "logs";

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
      convertEol: true,
      disableStdin: readOnly,
      cursorInactiveStyle: readOnly ? 'none' : 'outline',
      allowTransparency: true,
      fontFamily: 'monospace',
      fontSize: 13,
      lineHeight: 1.4,
      theme: { background: '#00000000', foreground: '#e4ecf5' }
    });

    const fitAddon = new FitAddon();

    this.terminal.loadAddon(fitAddon);
    this.terminal.open(this.el);

    fitAddon.fit();

    // The size of a character is only measured when the font is set
    document.fonts.load('13px "IBM Plex Mono"').then(() => {
      if (!this.terminal || !this.el.isConnected) return;

      this.terminal.options.fontFamily = '"IBM Plex Mono", monospace';
      fitAddon.fit();
    });

    if (this.el.dataset.type === "shell") {
      this.terminal.onData(data => this.channel?.push("write", { data }));
    }

    this.channel.on("read", (content: ArrayBuffer) => this.terminal?.write(new Uint8Array(content)));
    if (!embedded) {
      this.channel.on("closed", () => window.close());
      this.terminal.focus();
    }

    // On cmd + k clear the terminal
    this.terminal.attachCustomKeyEventHandler(e => {
      if (e.key === 'k' && e.metaKey) {
        this.terminal?.clear();
        return false;
      }
      return true;
    });

    this.observer = new ResizeObserver(() => fitAddon.fit());
    this.observer.observe(this.el);
  }

  destroyed() {
    this.observer?.disconnect();
    this.channel?.leave();
    this.terminal?.dispose();
  }
}

export default makeHook(TerminalHook);