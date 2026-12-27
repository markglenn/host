import Sortable from 'sortablejs';
import { Hook, makeHook } from '../../vendor/phoenix_typed_hook';

// Lets the apps on the home screen be dragged, inside of their widget
class HomeAppsHook extends Hook {
  sortable?: Sortable;

  mounted() {
    this.sortable = Sortable.create(this.el, {
      draggable: '[data-app]',
      filter: 'button',
      preventOnFilter: false,
      animation: 150,
      forceFallback: true,
      fallbackOnBody: true,
      fallbackTolerance: 4,
      delay: 180,
      delayOnTouchOnly: true,
      onEnd: ({ item, newDraggableIndex }) => {
        this.pushEvent("move-app", { key: item.dataset.app, index: newDraggableIndex });
      }
    });

    this.handleEvent("focus-app", ({ key, direction }) => {
      this.el.querySelector<HTMLElement>(`[data-app="${CSS.escape(key)}"] [data-direction="${direction}"]`)?.focus();
    });
  }

  destroyed() {
    this.sortable?.destroy();
  }
}

export default makeHook(HomeAppsHook);
