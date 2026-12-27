import { Hook, makeHook } from '../../vendor/phoenix_typed_hook';

// Shows a moment in the time zone and language of the browser
class LocalTimeHook extends Hook {
  mounted() {
    const time = new Date(this.el.getAttribute('datetime')!);
    this.el.textContent = time.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
  }
}

export default makeHook(LocalTimeHook);
