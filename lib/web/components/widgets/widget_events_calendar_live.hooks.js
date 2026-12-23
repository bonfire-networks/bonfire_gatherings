// Picking a day whose events are already in the page's list scrolls to them and marks the day here, without telling the server. Any other click is left to the button's `phx-click`, which narrows the list to the day (or clears it, on the day picked that way).

export default {
  mounted() {
    this.scrolled = null;
    this.picked = this.pickedByFilter();
    this.onClick = (event) => this.pickDay(event);
    // on the widget, so it runs before LiveView's own click listener (on window), which `stopPropagation` then keeps out
    this.el.addEventListener("click", this.onClick);
  },

  updated() {
    // a new filter pick replaces the mark, otherwise the patch just overwrote it and it is put back
    const picked = this.pickedByFilter();
    if (picked !== this.picked) this.scrolled = null;
    this.picked = picked;
    if (this.scrolled) this.mark(this.scrolled);
  },

  destroyed() {
    this.el.removeEventListener("click", this.onClick);
  },

  pickDay(event) {
    const button = event.target.closest("[data-role=calendar_day]");
    if (!button) return;
    const date = button.dataset.date;

    if (this.scrolled === date) {
      event.stopPropagation();
      this.scrolled = null;
      this.mark(null);
      return;
    }

    const group = !button.hasAttribute("data-picked") && document.querySelector(`[data-role="events_day_group"][data-date="${date}"]`);

    if (!group) {
      this.scrolled = null;
      return;
    }

    event.stopPropagation();
    this.scrolled = date;
    this.mark(date);
    const still = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    group.scrollIntoView({ behavior: still ? "auto" : "smooth", block: "start" });
  },

  // presses the day scrolled to, or with none the day picked by filter, as the server rendered it
  mark(date) {
    this.el.querySelectorAll("[data-role=calendar_day]").forEach((button) => {
      const pressed = date ? button.dataset.date === date : button.hasAttribute("data-picked");
      button.setAttribute("aria-pressed", String(pressed));
    });
  },

  pickedByFilter() {
    return this.el.querySelector("[data-role=calendar_day][data-picked]")?.dataset.date || null;
  },
};
