import { carryCampaign } from "../campaign-links.mjs";

let library;

function loadGoogleIdentity() {
  if (window.google?.accounts?.id) return Promise.resolve();
  if (!library) {
    library = new Promise((resolve, reject) => {
      const script = document.createElement("script");
      script.src = "https://accounts.google.com/gsi/client";
      script.async = true;
      script.onload = resolve;
      script.onerror = () => {
        library = undefined;
        script.remove();
        reject(new Error("Google sign-in could not load"));
      };
      document.head.appendChild(script);
    });
  }
  return library;
}

export const GoogleOneTap = {
  async mounted() {
    try {
      if (!window.isSecureContext || !("IdentityCredential" in window) || window.top !== window.self) return;

      this.abortController = new AbortController();
      this.onPageHide = () => this.destroyed();
      window.addEventListener("pagehide", this.onPageHide, { once: true });

      const response = await fetch(this.el.dataset.startUrl, {
        method: "POST",
        credentials: "same-origin",
        signal: this.abortController.signal,
      });
      if (!response.ok) return;
      const { client_id, nonce, csrf_token } = await response.json();
      if (!client_id || !nonce || !csrf_token || this.abortController.signal.aborted || !this.el.isConnected) return;

      await loadGoogleIdentity();
      if (this.abortController.signal.aborted || !this.el.isConnected) return;

      const form = this.el.querySelector("form");
      google.accounts.id.initialize({
        client_id,
        nonce,
        auto_select: false,
        // Older Google clients require this opt-in; current clients use the browser by default.
        use_fedcm_for_prompt: true,
        callback: (response) => {
          try {
            const credential = response?.credential;
            if (
              typeof credential !== "string" ||
              !credential ||
              this.abortController.signal.aborted ||
              !form?.isConnected
            )
              return;
            form.elements._csrf_token.value = csrf_token;
            form.elements.credential.value = credential;
            form.elements.nonce.value = nonce;
            // One Tap has no OAuth round trip to hold the campaign, so the
            // page's campaign goes along in the form's URL, as on links.
            const action = carryCampaign(form.getAttribute("action"), window.location.href, document.referrer);
            if (action) form.setAttribute("action", action);
            form.requestSubmit();
          } catch {
            // Google invokes this after mounted returns, outside its error handler.
          }
        },
      });
      this.prompted = true;
      google.accounts.id.prompt();
    } catch {
      // Existing sign-in options remain available when One Tap cannot run.
    }
  },

  destroyed() {
    const prompted = this.prompted;
    this.prompted = false;
    try {
      this.abortController?.abort();
      window.removeEventListener("pagehide", this.onPageHide);
      if (prompted) window.google?.accounts?.id?.cancel?.();
    } catch {
      // A third-party cleanup error must not interrupt LiveView navigation.
    }
  },
};
