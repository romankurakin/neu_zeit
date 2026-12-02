import type {
  PublicKeyCredentialCreationOptionsJSON,
  PublicKeyCredentialRequestOptionsJSON,
} from "@simplewebauthn/browser";
import {
  WebAuthnError,
  browserSupportsWebAuthn,
  startAuthentication,
  startRegistration,
} from "@simplewebauthn/browser";
import { csrfToken } from "@/js/csrf";

/*
 * Buttons from NeuZeitWeb.SignInHTML.passkey_button/1 run a passkey ceremony.
 * The server issues the options with a fresh challenge, the device creates or
 * uses a passkey, and the server checks the answer and names the page to open.
 */

interface Reply {
  readonly ok: boolean;
  readonly payload: unknown;
}

/** A refusal from the server, with the message it gave. */
class ServerRefusalError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "ServerRefusalError";
  }
}

const postJson = async (url: string, body: unknown): Promise<Reply> => {
  const response = await fetch(url, {
    body: JSON.stringify(body),
    headers: { "content-type": "application/json", "x-csrf-token": csrfToken() },
    method: "POST",
  });
  const payload: unknown = await response.json();
  return { ok: response.ok, payload };
};

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null;

/** Returns a text field of a server reply, or an empty string. */
const textField = (payload: unknown, key: "error" | "redirect") => {
  if (isRecord(payload) && typeof payload[key] === "string") {
    return payload[key];
  }
  return "";
};

// NeuZeitWeb.Passkeys builds both kinds of options; registration names a user.
const isCreationOptions = (value: unknown): value is PublicKeyCredentialCreationOptionsJSON =>
  isRecord(value) && typeof value.challenge === "string" && isRecord(value.user);

const isRequestOptions = (value: unknown): value is PublicKeyCredentialRequestOptionsJSON =>
  isRecord(value) && typeof value.challenge === "string" && !("user" in value);

const askDevice = (ceremony: string | undefined, options: unknown) => {
  if (ceremony === "register" && isCreationOptions(options)) {
    return startRegistration({ optionsJSON: options });
  }
  if (ceremony === "sign-in" && isRequestOptions(options)) {
    return startAuthentication({ optionsJSON: options });
  }
  throw new ServerRefusalError("");
};

const runCeremony = async (button: HTMLButtonElement) => {
  const { challengeUrl = "", passkey, responseUrl = "" } = button.dataset;
  const options = await postJson(challengeUrl, {});
  if (!options.ok) {
    throw new ServerRefusalError(textField(options.payload, "error"));
  }

  const result = await postJson(responseUrl, await askDevice(passkey, options.payload));
  const redirect = textField(result.payload, "redirect");
  if (!result.ok || redirect === "") {
    throw new ServerRefusalError(textField(result.payload, "error"));
  }
  globalThis.location.assign(redirect);
};

const failureMessage = (button: HTMLButtonElement, error: unknown) => {
  const { dataset } = button;
  if (error instanceof ServerRefusalError && error.message !== "") {
    return error.message;
  }
  if (
    error instanceof WebAuthnError &&
    error.code === "ERROR_AUTHENTICATOR_PREVIOUSLY_REGISTERED"
  ) {
    return dataset.registeredMessage;
  }
  // The person closed the device prompt, or it timed out.
  if (error instanceof Error && ["AbortError", "NotAllowedError"].includes(error.name)) {
    return dataset.cancelledMessage;
  }
  return dataset.failedMessage;
};

const setUpButton = (button: HTMLButtonElement) => {
  const status = document.querySelector(`#${CSS.escape(button.dataset.status ?? "")}`);
  const report = (text = "") => {
    if (status instanceof HTMLElement) {
      status.textContent = text;
    }
  };

  if (!browserSupportsWebAuthn()) {
    button.disabled = true;
    report(button.dataset.unsupportedMessage);
    return;
  }

  button.addEventListener("click", () => {
    button.disabled = true;
    report();
    runCeremony(button)
      .catch((error: unknown) => {
        report(failureMessage(button, error));
      })
      .finally(() => {
        button.disabled = false;
      });
  });
};

export const setUpPasskeys = () => {
  for (const button of document.querySelectorAll("button[data-passkey]")) {
    if (button instanceof HTMLButtonElement) {
      setUpButton(button);
    }
  }
};
