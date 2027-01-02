// The search palette, adapted from the Tuist dashboard's DashboardSearch hook
// (server/assets/app/js/DashboardSearch.mjs). Pages are matched here; records
// come from AtlasWeb.DashboardSearchController.

// This only drives navigation and completion. The server validates the query.
export function queryParts(query) {
  const tokens = [...query.matchAll(/"[^"]*"|\S+/g)].map(([token]) => token)
  const types = tokens.filter((token) => /^is:/i.test(token)).map((token) => token.slice(3).toLowerCase())
  const terms = tokens.filter((token) => !/^is:/i.test(token)).map((token) => token.replace(/^"|"$/g, ""))
  return {types, terms: terms.filter(Boolean)}
}

export function matchingPages(pages, query) {
  const {terms} = queryParts(query)
  const term = terms.join(" ").toLocaleLowerCase()
  return pages
    .filter((page) =>
      terms.every((word) =>
        `${page.title} ${page.keywords ?? ""} ${page.path}`.toLocaleLowerCase().includes(word.toLocaleLowerCase()),
      ),
    )
    .map((page) => {
      const title = page.title.toLocaleLowerCase()
      return {...page, score: title === term ? 0 : title.startsWith(term) ? 1 : 2}
    })
    .sort((a, b) => a.score - b.score)
    .slice(0, 10)
}

export function filterSuggestions(query, caret, types, labels) {
  const token = [...query.matchAll(/\S+/g)].find(
    (match) => match.index <= caret && match.index + match[0].length >= caret,
  )
  if (!token) return []
  const start = token.index
  const end = start + token[0].length
  const value = query.slice(start, caret).toLowerCase()
  if (!value || queryParts(query.slice(0, start) + query.slice(end)).types.length > 0) return []
  const candidates = value.startsWith("is:") ? ["page", ...types].map((type) => `is:${type}`) : ["is:"]
  return candidates
    .filter((item) => item.startsWith(value) && item !== value)
    .slice(0, 7)
    .map((item) => ({
      type: "filter",
      title: item,
      subtitle: item === "is:" ? `is:task · ${labels.filter_description}` : labels[item.slice(3)],
      query: query.slice(0, start) + item + query.slice(end),
      caret: start + item.length,
    }))
}

export function navigationStep(event) {
  if (event.isComposing || event.metaKey || event.altKey) return 0
  if (event.key === "ArrowDown") return 1
  if (event.key === "ArrowUp") return -1
  return 0
}

export function searchShortcut(event) {
  return (
    !event.repeat &&
    !event.isComposing &&
    !event.altKey &&
    !event.shiftKey &&
    Boolean(event.metaKey || event.ctrlKey) &&
    event.key.toLowerCase() === "k"
  )
}

const pathname = (page) => page.path.split("?")[0]

export default {
  mounted() {
    this.dialog = this.el.querySelector("dialog")
    this.input = this.el.querySelector("input")
    this.list = this.el.querySelector("[role=listbox]")
    this.status = this.el.querySelector("[role=status]")
    this.empty = this.el.querySelector("[data-part=search-empty]")
    this.error = this.el.querySelector("[data-part=search-error]")
    this.validation = this.el.querySelector("[data-part=search-validation]")
    this.labels = JSON.parse(this.el.dataset.labels)
    this.types = JSON.parse(this.el.dataset.types)
    this.sequence = 0
    this.items = []
    this.resources = []
    this.selected = 0
    this.recentPages = []
    this.rememberPage = () => {
      try {
        const key = this.el.dataset.recentKey
        const stored = JSON.parse(localStorage.getItem(key) || "[]")
        this.recentPages = Array.isArray(stored) ? stored.filter((path) => typeof path === "string").slice(0, 5) : []
        const current = window.location.pathname
        if (!JSON.parse(this.el.dataset.pages).some((page) => pathname(page) === current)) return
        this.recentPages = [current, ...this.recentPages.filter((path) => path !== current)].slice(0, 5)
        localStorage.setItem(key, JSON.stringify(this.recentPages))
      } catch {
        /* Browser storage is optional, never authorization. */
      }
    }
    this.rememberPage()
    this.open = (event) => {
      if (this.dialog.open) return
      this.returnFocus = event?.target?.closest?.("button") ?? document.activeElement
      this.input.value = ""
      this.resources = []
      this.queryError = null
      this.selected = 0
      this.error.hidden = true
      this.dialog.showModal()
      this.input.focus()
      this.render()
    }
    this.stopSearch = () => {
      clearTimeout(this.timer)
      this.request?.abort()
      this.sequence++
      this.loading = false
    }
    this.closed = () => {
      this.stopSearch()
      this.returnFocus?.focus()
    }
    this.onInput = (event) => {
      this.stopSearch()
      this.resources = []
      this.queryError = null
      this.selected = 0
      this.error.hidden = true
      this.loading = this.input.value.trim() !== ""
      this.render()
      if (this.loading && !event?.isComposing) this.timer = setTimeout(() => this.load(), 300)
    }
    this.onKey = (event) => {
      const inputFocused = event.target === this.input
      const inResults = this.list.contains(event.target)
      const step = this.dialog.open && (inputFocused || inResults) ? navigationStep(event) : 0
      if (step && this.items.length) {
        event.preventDefault()
        this.selected = (this.selected + step + this.items.length) % this.items.length
        this.select()
        if (inResults) this.items[this.selected].focus()
        this.items[this.selected].scrollIntoView({block: "nearest"})
      } else if (searchShortcut(event)) {
        event.preventDefault()
        if (this.dialog.open) this.dialog.close()
        else this.open(event)
      } else if (this.dialog.open && !event.isComposing) {
        if (inputFocused && event.key === "Tab" && !event.shiftKey && this.items.length) {
          event.preventDefault()
          this.items[this.selected].focus()
        } else if ((inputFocused || inResults) && event.key === "Enter") {
          event.preventDefault()
          this.items[this.selected]?.click()
        } else if (inResults && event.key.length === 1 && !event.ctrlKey && !event.metaKey && !event.altKey) {
          event.preventDefault()
          this.input.focus()
          this.input.value += event.key
          this.onInput()
        }
      }
    }
    // Window capture runs before any document listener, so Escape closes only the
    // search and not a modal open underneath it.
    this.onEscape = (event) => {
      if (!this.dialog.open || event.isComposing || event.key !== "Escape") return
      event.preventDefault()
      event.stopPropagation()
      this.dialog.close()
    }
    this.onClick = (event) => {
      if (event.target.closest("[data-close]")) this.dialog.close()
      if (event.target.closest("[data-retry]")) this.load()
      const item = event.target.closest("[role=option]")
      if (item) {
        this.selected = this.items.indexOf(item)
        const result = this.results[this.selected]
        if (result.type === "filter") {
          event.preventDefault()
          this.input.value = result.query
          this.input.focus()
          this.input.setSelectionRange(result.caret, result.caret)
          this.onInput()
        }
      }
      if (event.target === this.dialog) {
        const rect = this.dialog.getBoundingClientRect()
        if (
          event.clientX < rect.left ||
          event.clientX > rect.right ||
          event.clientY < rect.top ||
          event.clientY > rect.bottom
        ) {
          this.dialog.close()
        }
      }
    }
    this.onMove = (event) => {
      const item = event.target.closest("[role=option]")
      if (item) {
        this.selected = this.items.indexOf(item)
        this.select()
      }
    }
    this.onNavigation = () => {
      if (this.dialog.open) this.dialog.close()
    }
    document.addEventListener("dashboard-search:open", this.open)
    document.addEventListener("keydown", this.onKey)
    window.addEventListener("keydown", this.onEscape, true)
    window.addEventListener("phx:page-loading-start", this.onNavigation)
    // The layout stays mounted between pages of one live session.
    window.addEventListener("phx:page-loading-stop", this.rememberPage)
    this.input.addEventListener("input", this.onInput)
    // Inputs during an IME composition are skipped, and Chrome fires none after it.
    this.input.addEventListener("compositionend", this.onInput)
    this.dialog.addEventListener("click", this.onClick)
    this.dialog.addEventListener("close", this.closed)
    this.list.addEventListener("pointermove", this.onMove)
    this.list.addEventListener("focusin", this.onMove)
    document.querySelectorAll("[data-search-shortcut]").forEach((hint) => {
      hint.textContent = /Mac|iPhone|iPad/.test(navigator.platform) ? "⌘ K" : "Ctrl K"
    })
  },

  async load() {
    this.stopSearch()
    const sequence = this.sequence
    this.request = new AbortController()
    this.loading = true
    this.error.hidden = true
    this.render()
    try {
      const response = await fetch(this.el.dataset.endpoint, {
        method: "POST",
        credentials: "same-origin",
        signal: this.request.signal,
        headers: {
          "content-type": "application/json",
          accept: "application/json",
          "x-csrf-token": document.querySelector("meta[name=csrf-token]").content,
        },
        body: JSON.stringify({query: this.input.value.trim()}),
      })
      // 422 explains what is wrong with the query.
      if (!response.ok && response.status !== 422) throw new Error("Search unavailable")
      const data = await response.json()
      if (sequence !== this.sequence || !this.dialog.open) return
      this.resources = data.results ?? []
      this.queryError = data.error
      this.error.hidden = !data.unavailable?.length
    } catch (error) {
      if (error.name === "AbortError" || sequence !== this.sequence || !this.dialog.open) return
      this.resources = []
      this.error.hidden = false
    }
    this.loading = false
    this.render()
    this.error.querySelector("span").textContent = this.labels.unavailable
  },

  searchResults() {
    const query = this.input.value
    const {types, terms} = queryParts(query)
    const suggestions = filterSuggestions(query, this.input.selectionStart ?? query.length, this.types, this.labels)
    let pages = []
    if (!this.queryError && types.every((type) => type === "page")) {
      const catalog = JSON.parse(this.el.dataset.pages)
      if (query.trim()) {
        pages = matchingPages(catalog, query)
      } else {
        const recent = this.recentPages
          .filter((path) => path !== globalThis.location?.pathname)
          .flatMap((path) => {
            const page = catalog.find((page) => pathname(page) === path)
            return page ? [{...page, group: "recent"}] : []
          })
          .slice(0, 3)
        pages = [...recent, ...catalog.filter((page) => !recent.some((visit) => visit.path === page.path))]
      }
      pages = pages.map((page) => ({...page, type: "page"}))
    }
    const results = [...suggestions, ...pages, ...(this.queryError || !query.trim() ? [] : this.resources)]
    const text = terms.join(" ").toLocaleLowerCase()
    if (text && types.length === 0 && this.labels.documentation.toLocaleLowerCase().includes(text)) {
      results.push({type: "help", title: this.labels.documentation, path: this.el.dataset.documentation})
    }
    return results
  },

  render() {
    const focused = this.list.contains(document.activeElement)
    const results = this.searchResults()
    this.validation.hidden = !this.queryError || results.some((result) => result.type === "filter")
    this.validation.textContent = this.queryError || ""
    this.input.setAttribute("aria-invalid", String(!this.validation.hidden))
    const groups = new Map()
    for (const result of results) {
      const group = result.group ?? result.type
      if (!groups.has(group)) groups.set(group, [])
      groups.get(group).push(result)
    }
    // Remove only our groups: overlays such as Amp's review widget may attach inside the listbox.
    this.list.querySelectorAll(":scope > [role=group]").forEach((group) => group.remove())
    this.results = []
    for (const [key, group] of groups) {
      const section = document.createElement("div")
      section.setAttribute("role", "group")
      section.setAttribute("aria-label", this.labels[key])
      const heading = document.createElement("p")
      heading.className = "dashboard-search-group"
      heading.textContent = this.labels[key]
      heading.setAttribute("aria-hidden", "true")
      section.append(heading)
      for (const result of group) section.append(this.option(result))
      this.list.append(section)
    }
    this.items = [...this.list.querySelectorAll("[role=option]")]
    this.selected = Math.min(this.selected, Math.max(0, this.items.length - 1))
    this.select()
    if (focused) (this.items[this.selected] ?? this.input).focus()
    this.list.hidden = this.items.length === 0
    this.empty.hidden = this.loading || this.items.length > 0 || !this.validation.hidden || !this.error.hidden
    this.empty.querySelector("[data-part=title]").textContent = this.labels.empty_title.replace(
      "%{query}",
      () => this.input.value.trim(),
    )
    this.input.setAttribute("aria-busy", String(Boolean(this.loading)))
    this.status.toggleAttribute("data-loading", Boolean(this.loading))
    // Only show "Searching…" when there is nothing else to look at, so refining a
    // query with visible results does not flash it.
    this.status.toggleAttribute("data-visible", Boolean(this.loading) && this.items.length === 0)
    this.status.toggleAttribute("data-empty", !this.empty.hidden)
    this.status.textContent = this.loading ? this.labels.loading : !this.empty.hidden ? this.labels.empty : ""
  },

  option(result) {
    const link = document.createElement(result.path ? "a" : "button")
    if (result.path) link.href = result.path
    else link.type = "button"
    link.id = `dashboard-search-result-${this.results.length}`
    this.results.push(result)
    link.tabIndex = -1
    link.setAttribute("role", "option")
    const icon = document.createElement("span")
    icon.className = "dashboard-search-result-icon"
    icon.setAttribute("aria-hidden", "true")
    icon.append(
      this.el.querySelector(`[data-icon="${result.icon ?? `type-${result.type}`}"]`).content.cloneNode(true),
    )
    const text = document.createElement("span")
    text.className = "dashboard-search-result-text"
    if (result.hierarchy) {
      const hierarchy = document.createElement("span")
      hierarchy.className = "dashboard-search-hierarchy"
      hierarchy.textContent = `${result.hierarchy} ›`
      text.append(hierarchy)
    }
    const title = document.createElement("strong")
    title.textContent = result.title
    text.append(title)
    if (result.subtitle) {
      const subtitle = document.createElement("small")
      subtitle.textContent = result.subtitle
      subtitle.title = result.subtitle
      text.append(subtitle)
    }
    const enter = document.createElement("span")
    enter.className = "dashboard-search-enter"
    enter.setAttribute("aria-hidden", "true")
    enter.append(this.el.querySelector("[data-enter-icon]").content.cloneNode(true))
    link.append(icon, text, enter)
    return link
  },

  select() {
    this.items.forEach((item, index) => item.setAttribute("aria-selected", String(index === this.selected)))
    if (this.items[this.selected]) this.input.setAttribute("aria-activedescendant", this.items[this.selected].id)
    else this.input.removeAttribute("aria-activedescendant")
  },

  destroyed() {
    this.stopSearch()
    if (this.dialog.open) this.dialog.close()
    document.removeEventListener("dashboard-search:open", this.open)
    document.removeEventListener("keydown", this.onKey)
    window.removeEventListener("keydown", this.onEscape, true)
    window.removeEventListener("phx:page-loading-start", this.onNavigation)
    window.removeEventListener("phx:page-loading-stop", this.rememberPage)
  },
}
