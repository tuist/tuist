let loading;

function loadCastle(pk) {
  if (!loading) {
    loading = new Promise((resolve, reject) => {
      const script = document.createElement("script");
      script.src = "https://cdn.jsdelivr.net/npm/@castleio/castle-js@2.8.5/dist/castle.browser.js";
      script.integrity = "sha384-3bjdgArmvJK4HJTVbNCQKz6mJ3tylWD9vKNiQvrD6HKlk19SuTBcOkQ8DLQL0br9";
      script.crossOrigin = "anonymous";
      script.onload = resolve;
      script.onerror = reject;
      document.head.appendChild(script);
    })
      .then(() => window.Castle.configure({ pk }))
      .catch(() => {
        loading = null;
        return null;
      });
  }
  return loading;
}

export default {
  mounted() {
    const sdk = loadCastle(this.el.dataset.publishableKey);
    const field = this.el.querySelector("input");
    this.form = this.el.closest("form");
    this.onSubmit = async (event) => {
      if (this.ready) return;
      event.preventDefault();
      event.stopImmediatePropagation();
      if (this.pending) return;
      this.pending = true;

      // Always submit a fresh token, or an empty field so the server can
      // show the verification error even when the browser blocks the SDK.
      let timer;
      const timeout = new Promise((resolve) => (timer = setTimeout(() => resolve(""), 5000)));
      const token = sdk.then((castle) => castle?.createRequestToken()).catch(() => "");
      const value = await Promise.race([token, timeout]);
      clearTimeout(timer);
      // Browsers ignore requestSubmit while the original click is still
      // dispatching, even if the SDK already resolved its promise.
      await new Promise((resolve) => setTimeout(resolve, 0));
      this.pending = false;
      if (!this.form) return;
      field.value = value || "";
      this.ready = true;
      try {
        this.form.requestSubmit(event.submitter);
      } finally {
        this.ready = false;
        field.value = "";
      }
    };
    this.form.addEventListener("submit", this.onSubmit, true);
  },

  destroyed() {
    this.form.removeEventListener("submit", this.onSubmit, true);
    this.form = null;
  },
};
