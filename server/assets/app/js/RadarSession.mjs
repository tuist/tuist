const SCRIPT_URL = "https://js.stripe.com/endive/radar.js";
// The longest a sign-up waits for Stripe. A sign-up without a session goes
// through and carries the reason instead.
const TIMEOUT_MS = 2000;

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
    const { radarSession } = await window.Radar(publishableKey).createRadarSession();
    return radarSession?.id ? { id: radarSession.id } : { error: "session_failed" };
  } catch {
    return { error: "session_failed" };
  }
}

function withTimeout(promise) {
  return new Promise((resolve) => {
    const timeout = setTimeout(() => resolve({ error: "timeout" }), TIMEOUT_MS);
    promise.then((value) => {
      clearTimeout(timeout);
      resolve(value);
    });
  });
}

// Fills the form's hidden fields with a Stripe Radar session, or with why there
// is none. Sessions expire quickly, so it holds each submit, creates one, and
// submits again.
const RadarSession = {
  mounted() {
    this.form = this.el.closest("form");
    this.sessionField = this.el.querySelector("[name='radar-session']");
    // Missing when a server from before this field rendered the form, during a deploy.
    this.errorField = this.el.querySelector("[name='radar-session-error']");
    this.state = "idle";
    loadScript().catch(() => {});

    this.onSubmit = (event) => {
      if (this.state === "ready") {
        this.state = "idle";
        return;
      }

      event.preventDefault();
      event.stopImmediatePropagation();
      if (this.state === "creating") return;

      this.state = "creating";
      withTimeout(createSession(this.el.dataset.publishableKey)).then(({ id, error }) => {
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
  },

  destroyed() {
    this.form.removeEventListener("submit", this.onSubmit, true);
  },
};

export default RadarSession;
