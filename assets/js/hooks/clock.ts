import { Hook, makeHook } from '../../vendor/phoenix_typed_hook';

// Shows the time of the browser, which can be in another time zone than the server
class ClockHook extends Hook {
  timer?: number;

  mounted() {
    this.update();
    this.timer = window.setInterval(() => this.update(), 1000);
  }

  destroyed() {
    window.clearInterval(this.timer);
  }

  update() {
    const now = new Date();
    const hour = now.getHours();

    const time = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' })
      .formatToParts(now)
      .filter(part => part.type !== 'dayPeriod')
      .map(part => part.value)
      .join('')
      .trim();

    this.set('greeting', hour < 5 || hour >= 18 ? 'Good evening' : hour < 12 ? 'Good morning' : 'Good afternoon');
    this.set('time', time);
    this.set('date', now.toLocaleDateString(undefined, { weekday: 'long', month: 'long', day: 'numeric' }));
  }

  set(name: string, value: string) {
    const el = this.el.querySelector(`[data-clock="${name}"]`);
    if (el && el.textContent !== value) el.textContent = value;
  }
}

export default makeHook(ClockHook);
