import { Hook, makeHook } from '../../vendor/phoenix_typed_hook';

// Keys for the window, which all start with Alt + Shift as shells and browsers use most
// others. Buttons tell theirs with data-shortcut.
class TerminalPage extends Hook {
  onKeyDown?: (event: KeyboardEvent) => void;
  onOpen?: (event: Event) => void;
  shownTab?: string;

  mounted() {
    this.showTab();

    // From the Manage page, when this window was already open
    this.onOpen = event => this.pushEvent("pick", { id: (event as CustomEvent).detail.container });
    window.addEventListener("homeyard:open-terminal", this.onOpen);

    this.onKeyDown = event => {
      if (!event.altKey || !event.shiftKey || event.ctrlKey || event.metaKey) return;

      const action = this.actionFor(event.code);
      if (!action) return;

      // Before the terminal gets it
      event.preventDefault();
      event.stopPropagation();
      action();
    };
    window.addEventListener("keydown", this.onKeyDown, true);

    // The arrows go through what was found in the list of containers
    this.el.addEventListener("keydown", event => {
      const picker = (event.target as HTMLElement).closest<HTMLElement>("[data-picker]");
      const step = { ArrowDown: 1, ArrowUp: -1 }[event.key];
      if (!picker || !step || event.altKey) return;

      event.preventDefault();
      const items = [...picker.querySelectorAll<HTMLElement>("input[type=search], [data-pick]")];
      const row = (event.target as HTMLElement).closest("li")?.querySelector<HTMLElement>("[data-pick]");
      const current = items.indexOf(row ?? event.target as HTMLElement);
      items[Math.min(Math.max(current + step, 0), items.length - 1)]?.focus();
    });
  }

  updated() {
    this.showTab();
  }

  // The bar with the tabs scrolls when there are many
  showTab() {
    const tab = this.el.querySelector("[data-tab-link][aria-current]")?.parentElement;
    if (tab && tab.id !== this.shownTab) tab.scrollIntoView({ block: "nearest", inline: "nearest" });
    this.shownTab = tab?.id;
  }

  actionFor(code: string): (() => void) | undefined {
    const step = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -1, ArrowDown: 1 }[code];

    if (!step) {
      const button = this.el.querySelector<HTMLButtonElement>(`[data-shortcut="${code}"]`);
      return button ? () => button.click() : undefined;
    }

    const tabs = code === "ArrowLeft" || code === "ArrowRight";
    const items = [...this.el.querySelectorAll<HTMLElement>(
      tabs ? "[data-tab-link]" : "[data-pane][data-active=true] .xterm-helper-textarea"
    )];
    const current = items.findIndex(item =>
      tabs ? item.hasAttribute("aria-current") : item === document.activeElement);
    const next = items[(current + step + items.length) % items.length];

    return () => tabs ? next?.click() : next?.focus();
  }

  destroyed() {
    if (this.onKeyDown) window.removeEventListener("keydown", this.onKeyDown, true);
    if (this.onOpen) window.removeEventListener("homeyard:open-terminal", this.onOpen);
  }
}

// The line between two terminals, which changes their sizes
class Splitter extends Hook {
  mounted() {
    this.el.addEventListener("pointerdown", event => {
      event.preventDefault();
      this.el.setPointerCapture(event.pointerId);
    });

    this.el.addEventListener("pointermove", event => {
      if (this.el.hasPointerCapture(event.pointerId)) this.moveTo(event.clientX, event.clientY);
    });

    this.el.addEventListener("keydown", event => {
      const step = { ArrowLeft: -24, ArrowUp: -24, ArrowRight: 24, ArrowDown: 24 }[event.key];
      if (!step || event.altKey) return;

      event.preventDefault();
      const box = this.el.getBoundingClientRect();
      this.moveTo(box.x + box.width / 2 + step, box.y + box.height / 2 + step);
    });

    // Back to equal parts
    this.el.addEventListener("dblclick", () => {
      for (const pane of this.el.parentElement!.querySelectorAll<HTMLElement>(":scope > section"))
        pane.style.flexGrow = "";
    });
  }

  moveTo(x: number, y: number) {
    const before = this.el.previousElementSibling as HTMLElement;
    const after = this.el.nextElementSibling as HTMLElement;
    if (!before || !after) return;

    // Small screens always have them below each other
    const row = getComputedStyle(this.el.parentElement!).flexDirection === "row";
    const [first, last] = [before.getBoundingClientRect(), after.getBoundingClientRect()];
    const [start, end, point] = row ? [first.left, last.right, x] : [first.top, last.bottom, y];
    const part = Math.min(Math.max((point - start) / (end - start), 0.1), 0.9);

    const grow = Number(getComputedStyle(before).flexGrow) + Number(getComputedStyle(after).flexGrow);
    before.style.flexGrow = String(grow * part);
    after.style.flexGrow = String(grow * (1 - part));
  }
}

export const TerminalPageHook = makeHook(TerminalPage);
export const SplitterHook = makeHook(Splitter);
