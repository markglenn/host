import { Hook, makeHook } from '../../vendor/phoenix_typed_hook';
import { createPasskey, passkeyError } from '../passkeys';

// Makes a passkey with the options from the server
class PasskeyHook extends Hook {
  mounted() {
    const button = this.el.querySelector<HTMLButtonElement>('[data-create]')!;
    const error = this.el.querySelector('[role=alert]')!;

    button.addEventListener('click', async () => {
      button.disabled = true;
      error.textContent = '';

      try {
        const response = await createPasskey(JSON.parse(this.el.dataset.options!));
        this.pushEventTo(this.el, 'created', response);
      } catch (reason) {
        error.textContent = passkeyError(reason).replace('was used', 'was made');
        button.disabled = false;
      }
    });
  }
}

export default makeHook(PasskeyHook);
