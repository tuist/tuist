// Defaults are the timeline inspector's. `onResize` gets each width the user
// chooses, not the ones the available space forces.
export function bindInspectorResize(
  divider,
  {
    availableWidth,
    setWidth,
    signal,
    minWidth = 180,
    reservedWidth = 260 + 24,
    defaultWidth = () => Math.min(240, availableWidth() * 0.25),
    initialWidth,
    onResize = () => {},
  },
) {
  let preferred = initialWidth;
  let current;
  let drag;
  const limits = () => ({ min: minWidth, max: Math.max(minWidth, availableWidth() - reservedWidth) });
  const update = () => {
    const { min, max } = limits();
    current = Math.max(min, Math.min(max, preferred ?? defaultWidth()));
    setWidth(current);
    divider.setAttribute("aria-valuemin", min);
    divider.setAttribute("aria-valuemax", max);
    divider.setAttribute("aria-valuenow", Math.round(current));
  };
  // The inspector sits after the divider in inline order: on the right in LTR, on the left in RTL.
  const inlineSign = () =>
    typeof getComputedStyle === "function" && getComputedStyle(divider).direction === "rtl" ? -1 : 1;
  const on = (name, fn) => divider.addEventListener(name, fn, { signal });
  const finish = (restore = false) => {
    if (!drag) return;
    const previous = drag;
    drag = null;
    if (restore) {
      preferred = previous.preferred;
      update();
    } else if (preferred !== previous.preferred) {
      onResize(preferred);
    }
    divider.removeAttribute("data-dragging");
    if (divider.hasPointerCapture(previous.id)) divider.releasePointerCapture(previous.id);
  };
  on("pointerdown", (event) => {
    if (event.button !== 0 || drag) return;
    event.preventDefault();
    divider.focus({ preventScroll: true });
    drag = { id: event.pointerId, x: event.clientX, width: current, preferred };
    divider.setPointerCapture(event.pointerId);
    divider.setAttribute("data-dragging", "");
  });
  on("pointermove", (event) => {
    if (!drag || event.pointerId !== drag.id) return;
    const { min, max } = limits();
    preferred = Math.max(min, Math.min(max, drag.width + inlineSign() * (drag.x - event.clientX)));
    update();
  });
  on("pointerup", (event) => {
    if (event.pointerId === drag?.id) finish();
  });
  on("pointercancel", () => finish(true));
  on("lostpointercapture", () => finish());
  on("keydown", (event) => {
    if (event.key === "Escape" && drag) {
      event.preventDefault();
      finish(true);
      return;
    }
    if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
    event.preventDefault();
    finish();
    const { min, max } = limits();
    preferred =
      event.key === "Home"
        ? min
        : event.key === "End"
          ? max
          : current + inlineSign() * (event.key === "ArrowLeft" ? 20 : -20);
    preferred = Math.max(min, Math.min(max, preferred));
    update();
    onResize(preferred);
  });
  signal.addEventListener("abort", () => finish(), { once: true });
  update();
  return update;
}
