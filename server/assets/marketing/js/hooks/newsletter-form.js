import { loadApi } from "../../../shared/js/turnstile-api.js";

// How long a submit waits for the challenge before going ahead without a
// token. Long enough for a visitor who is asked to tick the box.
const CHALLENGE_TIMEOUT_MS = 60000;

/*
 * Newsletter page: submits the subscribe form in place.
 *
 * The form posts as JSON-returning multipart to /newsletter and shows the
 * server's message in the
 * status line under the row — success or error — instead of navigating.
 * The button is disabled while the request is in flight; a network
 * failure falls back to the translated message the form carries in
 * data-error-message.
 *
 * Where Turnstile is on, the form carries an empty challenge slot. The
 * third-party script loads when the visitor first focuses the form, not on
 * every page view, and stays invisible unless Cloudflare wants an
 * interaction. Turnstile adds its token to the form as a hidden
 * `cf-turnstile-response` field. When the challenge cannot run, the form
 * still posts and the server decides, so turning the check off on the server
 * is enough to let everyone through.
 */
export const NewsletterForm = {
  mounted() {
    this.form = this.el;
    this.status = this.form.querySelector('[data-part="status"]');
    this.submit = this.form.querySelector('button[type="submit"]');
    this.challenge = this.form.querySelector('[data-part="turnstile"]');
    this.widgetId = null;
    this.challengeFailed = false;
    this.onSubmit = (event) => this.handleSubmit(event);
    this.onFocus = () => this.renderChallenge();
    this.form.addEventListener("submit", this.onSubmit);
    if (this.challenge) this.form.addEventListener("focusin", this.onFocus, { once: true });
  },

  destroyed() {
    this.form.removeEventListener("submit", this.onSubmit);
    this.form.removeEventListener("focusin", this.onFocus);
    this.settleChallenge();
    this.removeChallenge();
  },

  async handleSubmit(event) {
    event.preventDefault();
    if (this.submit.disabled) return;
    this.setStatus(null);
    this.submit.disabled = true;
    let subscribed = false;

    try {
      await this.challengeSettled();
      this.setStatus(null);
      const response = await fetch(this.form.action, {
        method: "POST",
        body: new FormData(this.form),
        credentials: "same-origin",
        headers: { Accept: "application/json" },
      });
      const result = await response.json();
      this.setStatus(result.message, result.success ? "success" : "error");
      subscribed = result.success;
      if (subscribed) this.form.reset();
    } catch (_error) {
      this.setStatus(this.form.dataset.errorMessage, "error");
    } finally {
      this.submit.disabled = false;
      // A token works once. After a success, a new challenge next to the
      // message would look like something is left to do, so the widget goes.
      if (subscribed) this.removeChallenge();
      else this.resetChallenge();
    }
  },

  // Renders the widget once. A failed load leaves `rendering` empty, so the
  // next submit tries again.
  renderChallenge() {
    this.rendering ??= loadApi()
      .then((turnstile) => {
        const settle = (failed) => {
          this.challengeFailed = failed;
          this.settleChallenge();
        };
        this.widgetId =
          turnstile.render(this.challenge, {
            sitekey: this.challenge.dataset.sitekey,
            action: this.challenge.dataset.action,
            appearance: "interaction-only",
            callback: () => settle(false),
            "error-callback": () => settle(true),
            "unsupported-callback": () => settle(true),
            // The widget stays visible after the visitor solves it, until the
            // next reset, so only a reset gives its space back.
            "before-interactive-callback": () => {
              this.challengeFailed = false;
              this.challenge.dataset.interactive = "";
              if (this.submit.disabled) this.setStatus(this.form.dataset.challengeMessage);
            },
          }) ?? null;
      })
      .catch(() => {
        this.rendering = null;
      });
    return this.rendering;
  },

  resetChallenge() {
    if (this.widgetId === null) return;
    this.challengeFailed = false;
    delete this.challenge.dataset.interactive;
    window.turnstile?.reset(this.widgetId);
  },

  removeChallenge() {
    if (this.widgetId === null) return;
    window.turnstile?.remove(this.widgetId);
    delete this.challenge.dataset.interactive;
    this.widgetId = null;
    this.rendering = null;
    this.challengeFailed = false;
  },

  // Resolves once there is a token, or once it is clear there will be none.
  async challengeSettled() {
    if (!this.challenge) return;
    await this.renderChallenge();
    if (this.widgetId === null || window.turnstile.getResponse(this.widgetId)) return;
    await new Promise((resolve) => {
      const timeout = window.setTimeout(resolve, CHALLENGE_TIMEOUT_MS);
      this.settleChallenge = () => {
        window.clearTimeout(timeout);
        resolve();
      };
      // It failed while the visitor was typing, which says nothing about now.
      if (this.challengeFailed) this.resetChallenge();
      else if ("interactive" in this.challenge.dataset) this.setStatus(this.form.dataset.challengeMessage);
    });
    this.settleChallenge = () => {};
  },

  settleChallenge() {},

  setStatus(message, status) {
    if (!this.status) return;
    if (!message) {
      this.status.hidden = true;
      this.status.textContent = "";
      delete this.status.dataset.status;
      return;
    }
    this.status.textContent = message;
    if (status) this.status.dataset.status = status;
    else delete this.status.dataset.status;
    this.status.hidden = false;
  },
};
