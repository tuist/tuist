const SCRIPT_URL = "https://js.stripe.com/endive/radar.js";
// The longest a session may take before a submit stops waiting for it, counted
// from when it was started. Stripe holds every session back for its invisible
// captcha, over two seconds even on a fast connection. A sign-up without a
// session goes through and carries the reason instead.
const TIMEOUT_MS = 5000;
// Stripe expires sessions "shortly after creation" without saying when, so an
// older one is replaced.
const MAX_AGE_MS = 60_000;

let scriptPromise = null;

function loadScript() {
  if (window.Radar) return Promise.resolve();

  scriptPromise ||= new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = SCRIPT_URL;
    script.async = true;
    script.onload = resolve;
    script.onerror = () => {
      scriptPromise = null;
      reject(new Error("radar-load-failed"));
    };
    document.head.appendChild(script);
  });

  return scriptPromise;
}

async function createSession(publishableKey) {
  try {
    await loadScript();
  } catch {
    return { error: "script_failed" };
  }

  try {
    // An instance answers every call with its first session, so each session
    // needs a new instance.
    const { radarSession } = await window.Radar(publishableKey).createRadarSession();
    return radarSession?.id ? { id: radarSession.id } : { error: "session_failed" };
  } catch {
    return { error: "session_failed" };
  }
}

function withTimeout(promise, timeoutMs) {
  return new Promise((resolve) => {
    const timeout = setTimeout(() => resolve({ error: "timeout" }), timeoutMs);
    promise.then((value) => {
      clearTimeout(timeout);
      resolve(value);
    });
  });
}

// Fills the form's hidden fields with a Stripe Radar session, or with why there
// is none. The session is started when the form opens, so that it is usually
// ready by the time of the submit, which is held until then.
const RadarSession = {
  mounted() {
    this.form = this.el.closest("form");
    this.sessionField = this.el.querySelector("[name='radar-session']");
    // Missing when a server from before this field rendered the form, during a deploy.
    this.errorField = this.el.querySelector("[name='radar-session-error']");
    this.state = "idle";

    this.refresh = () => {
      if (this.session && Date.now() - this.startedAt < MAX_AGE_MS) return;
      this.startedAt = Date.now();
      this.session = createSession(this.el.dataset.publishableKey);
    };
    this.refresh();

    this.onSubmit = (event) => {
      if (this.state === "ready") {
        this.state = "idle";
        return;
      }

      event.preventDefault();
      event.stopImmediatePropagation();
      if (this.state === "waiting") return;

      this.state = "waiting";
      this.refresh();
      const timeLeft = Math.max(0, this.startedAt + TIMEOUT_MS - Date.now());
      withTimeout(this.session, timeLeft).then(({ id, error }) => {
        this.sessionField.value = id ?? "";
        if (this.errorField) this.errorField.value = error ?? "";
        this.state = "ready";
        this.form.requestSubmit(event.submitter);
        // A submit the browser refused, such as over a field emptied in the
        // meantime, must not let the next one through with this session.
        this.state = "idle";
      });
    };
    // Capturing, so it runs before LiveView's own submit listener.
    this.form.addEventListener("submit", this.onSubmit, true);
    // Someone returning to a form left open gets a new session while they type.
    this.form.addEventListener("focusin", this.refresh);
  },

  destroyed() {
    this.form.removeEventListener("submit", this.onSubmit, true);
    this.form.removeEventListener("focusin", this.refresh);
  },
};

export default RadarSession;
