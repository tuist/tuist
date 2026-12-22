export default {
  mounted() {
    let blurred = false;
    this.handleBlur = () => {
      blurred = true;
    };

    // Delegated, because the deeplink can sit in a dropdown menu that renders after mount.
    this.handleOnClick = (event) => {
      if (!event.target.closest(this.el.dataset.deeplinkSelector)) return;

      blurred = false;
      setTimeout(() => {
        if (!blurred) {
          this.el.style.display = "flex";
        }
      }, 100);
    };

    document.addEventListener("click", this.handleOnClick);
    window.addEventListener("blur", this.handleBlur);
  },

  destroyed() {
    document.removeEventListener("click", this.handleOnClick);
    window.removeEventListener("blur", this.handleBlur);
  },
};
