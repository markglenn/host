import Sortable from 'sortablejs';
import { Hook, makeHook } from '../../vendor/phoenix_typed_hook';

// Lets the widgets in an area of the home screen be dragged, also to the other area
class HomeAreaHook extends Hook {
  sortable?: Sortable;

  mounted() {
    this.sortable = Sortable.create(this.el, {
      group: 'home',
      draggable: '[data-widget]',
      filter: 'button',
      preventOnFilter: false,
      animation: 150,
      // Browsers don't have dragging of their own for touch
      forceFallback: true,
      fallbackOnBody: true,
      fallbackTolerance: 4,
      // So that a page can still be scrolled
      delay: 180,
      delayOnTouchOnly: true,
      disabled: !this.editing(),
      onEnd: ({ item, to, newDraggableIndex }) => {
        this.pushEvent("move", { id: item.dataset.widget, area: to.dataset.area, index: newDraggableIndex });
      }
    });

    this.handleEvent("focus-widget", ({ id, direction }) => {
      this.el.querySelector<HTMLElement>(`#widget-${id} [data-direction="${direction}"]`)?.focus();
    });
  }

  updated() {
    this.sortable?.option('disabled', !this.editing());
  }

  destroyed() {
    this.sortable?.destroy();
  }

  editing() {
    return 'editing' in this.el.dataset;
  }
}

export default makeHook(HomeAreaHook);
