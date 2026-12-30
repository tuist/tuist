// Brings the target whose log is open into view, unless it already is: the one
// that broke can be hundreds of rows down. A name that is cut short shows in
// full on hover.
export default {
  mounted() {
    this.el.addEventListener("mouseover", ({ target }) => {
      const row = target.closest("[data-part='row']");
      if (!row) return;
      const cut = [...row.querySelectorAll("[data-part='name'], [data-part='directory']")].some(
        (part) => part.scrollWidth > part.clientWidth,
      );
      row.title = cut ? row.dataset.target : "";
    });
    this.reveal();
  },

  updated() {
    this.reveal();
  },

  reveal() {
    const row = this.el.querySelector("[data-part='row'][data-selected]");
    if (row?.id === this.revealed) return;
    this.revealed = row?.id;
    if (!row) return;

    const top = row.offsetTop - this.el.querySelector("[data-part='axis']").offsetHeight;
    const bottom = row.offsetTop + row.offsetHeight;
    if (top >= this.el.scrollTop && bottom <= this.el.scrollTop + this.el.clientHeight) return;
    this.el.scrollTop = row.offsetTop - (this.el.clientHeight - row.offsetHeight) / 2;
  },
};
