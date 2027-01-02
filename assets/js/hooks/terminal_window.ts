import { Hook, makeHook } from '../../vendor/phoenix_typed_hook';

// A link to the terminals, which are all in one window. When that is already open it
// comes to the front, and only loads again when it shows something else.
class TerminalWindow extends Hook {
  mounted() {
    this.el.addEventListener("click", event => {
      if (event.ctrlKey || event.metaKey || event.shiftKey) return;

      // Without an address, this leaves the page of an open window as it is
      const opened = window.open("", "homeyard-terminal", "popup,width=1000,height=650");
      // Blocked, so the link itself has to do
      if (!opened) return;
      event.preventDefault();

      const container = this.el.dataset.container;
      if (!opened.document.getElementById("terminal-page"))
        opened.location.href = (this.el as HTMLAnchorElement).href;
      else if (container)
        opened.dispatchEvent(new CustomEvent("homeyard:open-terminal", { detail: { container } }));

      opened.focus();
    });
  }
}

export default makeHook(TerminalWindow);
