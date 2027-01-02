// The server sends and gets bytes as base64url
const decode = (text: string) =>
  Uint8Array.from(atob(text.replace(/-/g, "+").replace(/_/g, "/")), char => char.charCodeAt(0));

const encode = (bytes: ArrayBuffer) =>
  btoa(Array.from(new Uint8Array(bytes), byte => String.fromCharCode(byte)).join(""))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

const supported = () => "PublicKeyCredential" in window;

// Browsers don't tell whether it was cancelled, took too long, or wasn't there
const message = (error: unknown) => {
  switch ((error as Error)?.name) {
    case "NotAllowedError": return "No passkey was used.";
    case "InvalidStateError": return "This device already has a passkey for Homeyard.";
    case "NotSupportedError":
    case "ConstraintError": return "This device can't keep passkeys. It may need a screen lock.";
    default: return "The browser couldn't use a passkey.";
  }
};

export async function createPasskey(options: any) {
  if (!supported()) throw new DOMException("", "NotSupportedError");

  const credential = await navigator.credentials.create({
    publicKey: {
      ...options,
      challenge: decode(options.challenge),
      user: { ...options.user, id: decode(options.user.id) },
      excludeCredentials: options.excludeCredentials.map((key: any) => ({ ...key, id: decode(key.id) }))
    }
  }) as PublicKeyCredential;

  const response = credential.response as AuthenticatorAttestationResponse;
  return {
    attestationObject: encode(response.attestationObject),
    clientDataJSON: encode(response.clientDataJSON)
  };
}

async function usePasskey(csrfToken: string) {
  const answer = await fetch("/login/passkey", { method: "POST", headers: { "x-csrf-token": csrfToken } });
  if (!answer.ok) throw new Error("Homeyard has no passkeys here");
  const options = await answer.json();

  const credential = await navigator.credentials.get({
    publicKey: { ...options, challenge: decode(options.challenge) }
  }) as PublicKeyCredential;

  const response = credential.response as AuthenticatorAssertionResponse;
  return {
    id: encode(credential.rawId),
    authenticatorData: encode(response.authenticatorData),
    signature: encode(response.signature),
    clientDataJSON: encode(response.clientDataJSON)
  };
}

// The login page isn't a LiveView, so this has no hook
export function setUpPasskeyLogin(csrfToken: string) {
  const form = document.querySelector<HTMLFormElement>("#passkey-login");
  if (!form || !supported()) return;

  const button = form.querySelector("button")!;
  const error = form.querySelector("[role=alert]")!;
  form.hidden = false;

  form.addEventListener("submit", async event => {
    event.preventDefault();
    button.disabled = true;
    error.textContent = "";

    try {
      const response = await usePasskey(csrfToken);
      form.querySelector<HTMLInputElement>("[name=passkey]")!.value = JSON.stringify(response);
      // Doesn't send the event again
      form.submit();
    } catch (reason) {
      error.textContent = `${message(reason)} Try again, or use the password.`;
      button.disabled = false;
    }
  });
}

export { message as passkeyError };
