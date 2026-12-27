import { Terminal } from '@xterm/xterm';
import { FitAddon } from "@xterm/addon-fit";
import { Hook, makeHook } from '../../vendor/phoenix_typed_hook';
import { Channel } from 'phoenix';

class TerminalHook extends Hook {
  terminal?: Terminal;
  channel?: Channel;
  observer?: ResizeObserver;
  ended = false;

  mounted() {
    // An embedded terminal is part of a page, instead of having its own window
    const embedded = 'embedded' in this.el.dataset;
    const readOnly = this.el.dataset.type === "logs";

    const foreground = getComputedStyle(this.el).getPropertyValue("--terminal-text").trim().split(" ").join(", ");

    const terminal = this.terminal = new Terminal({
      // A shell has a TTY, which already does this when it should
      convertEol: readOnly,
      disableStdin: readOnly,
      cursorInactiveStyle: readOnly ? 'none' : 'outline',
      allowTransparency: true,
      fontFamily: 'monospace',
      fontSize: 13,
      lineHeight: 1.4,
      theme: { background: '#00000000', foreground: `rgb(${foreground})` }
    });

    const fitAddon = new FitAddon();

    terminal.loadAddon(fitAddon);
    terminal.open(this.el);

    // The shell starts with this size
    fitAddon.fit();

    // The size of a character is only measured when the font is set
    document.fonts.load('13px "IBM Plex Mono"').then(() => {
      if (this.terminal !== terminal || !this.el.isConnected) return;

      terminal.options.fontFamily = '"IBM Plex Mono", monospace';
      fitAddon.fit();
    });

    // Connect to the terminal channel
    const channel = this.channel = window.userSocket.channel(`terminal:${this.el.dataset.type}:${this.el.dataset.topic}`, {
      container_id: this.el.dataset.containerId,
      cols: terminal.cols,
      rows: terminal.rows
    });

    channel.on("read", (content: ArrayBuffer) => terminal.write(new Uint8Array(content)));

    if (readOnly) {
      // This also runs after a reconnect, when the server sends the logs again
      channel.join().receive("ok", () => terminal.reset());
    } else {
      this.startShell(terminal, channel);
    }

    if (!embedded) terminal.focus();

    // On cmd + k clear the terminal
    terminal.attachCustomKeyEventHandler(e => {
      if (e.key === 'k' && e.metaKey) {
        terminal.clear();
        return false;
      }
      return true;
    });

    this.observer = new ResizeObserver(() => fitAddon.fit());
    this.observer.observe(this.el);
  }

  startShell(terminal: Terminal, channel: Channel) {
    let used = false;

    terminal.onData(data => {
      if (!this.ended) {
        used = true;
        channel.push("write", { data });
      } else if (data === "\r") {
        window.location.reload();
      }
    });

    terminal.onResize(({ cols, rows }) => {
      if (!this.ended) channel.push("resize", { cols, rows });
    });

    channel.on("closed", () => {
      this.endShell("The shell has ended.");

      // A shell that ends by itself failed to start, so leave its output to read
      if (used) window.close();
    });

    // The shell doesn't survive a lost connection
    channel.onError(() => this.endShell("Disconnected."));

    channel.join()
      .receive("error", ({ reason }) => this.endShell(`Could not start a shell: ${reason}`))
      .receive("timeout", () => this.endShell("Could not start a shell: no response."));
  }

  endShell(message: string) {
    if (this.ended || !this.terminal) return;
    this.ended = true;

    // Otherwise the channel joins again, which starts another shell
    this.channel?.leave();

    // Go back from the screen of a full screen program, such as an editor
    if (this.terminal.buffer.active.type === 'alternate') this.terminal.write("\x1b[?1049l");

    this.terminal.write(`\x1b[0m\x1b[?25h\r\n\x1b[33m${message}\x1b[0m\r\nPress Enter to start a new shell.\r\n`);
  }

  destroyed() {
    this.ended = true;
    this.observer?.disconnect();
    this.channel?.leave();
    this.terminal?.dispose();
  }
}

export default makeHook(TerminalHook);