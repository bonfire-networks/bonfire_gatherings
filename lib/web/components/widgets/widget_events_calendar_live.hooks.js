// Picking a day whose events are already in the page's list scrolls to them and marks the day here, without telling the server. Any other click is left to the link, which narrows the list to the day (or goes back to its month, on the day picked that way).

export default {
  mounted() {
    this.scrolled = null;
    this.picked = this.pickedByFilter();
    this.onClick = (event) => this.pickDay(event);
    // on the widget, so it runs before LiveView's own link listener (on window), which `stopPropagation` then keeps out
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
    // a click for a new tab or window is the browser's
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;

    const link = event.target.closest("[data-role=calendar_day]");
    if (!link) return;
    const date = link.dataset.date;

    if (this.scrolled === date) {
      this.stop(event);
      this.scrolled = null;
      this.mark(null);
      return;
    }

    const group = !link.hasAttribute("data-picked") && document.querySelector(`[data-role="events_day_group"][data-date="${date}"]`);

    if (!group) {
      this.scrolled = null;
      return;
    }

    this.stop(event);
    this.scrolled = date;
    this.mark(date);
    const still = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    group.scrollIntoView({ behavior: still ? "auto" : "smooth", block: "start" });
  },

  // neither LiveView nor the browser follows the link
  stop(event) {
    event.preventDefault();
    event.stopPropagation();
  },

  // marks the day scrolled to, or with none the day picked by filter, as the server rendered it
  mark(date) {
    this.el.querySelectorAll("[data-role=calendar_day]").forEach((link) => {
      const marked = date ? link.dataset.date === date : link.hasAttribute("data-picked");
      link.dataset.marked = String(marked);
      if (marked) link.setAttribute("aria-current", "true");
      else if (link.hasAttribute("data-today")) link.setAttribute("aria-current", "date");
      else link.removeAttribute("aria-current");
    });
  },

  pickedByFilter() {
    return this.el.querySelector("[data-role=calendar_day][data-picked]")?.dataset.date || null;
  },
};
