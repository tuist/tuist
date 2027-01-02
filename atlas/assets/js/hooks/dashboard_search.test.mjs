import assert from "node:assert/strict"
import test from "node:test"
import DashboardSearch, {filterSuggestions, matchingPages, queryParts, searchShortcut} from "./dashboard_search.mjs"

const pages = [
  {title: "Accounts", keywords: "Commercial Sales", path: "/commercial/sales/accounts?filter=prospect"},
  {title: "AI accounts", keywords: "Account settings", path: "/settings/llm-providers"},
  {title: "Notes", keywords: "Library", path: "/library/notes"},
]
const labels = {documentation: "Documentation", filter_description: "Type", note: "Notes"}
const paths = (results) => results.map((result) => result.path)

const search = (value, context = {}) =>
  DashboardSearch.searchResults.call({
    input: {value, selectionStart: value.length},
    el: {dataset: {pages: JSON.stringify(pages), documentation: "/docs"}},
    types: ["account", "note"],
    labels,
    recentPages: [],
    resources: [],
    ...context,
  })

test("splits type filters from quoted and plain terms", () => {
  assert.deepEqual(queryParts('IS:Note "two words" one'), {types: ["note"], terms: ["two words", "one"]})
})

test("matches pages by section and ranks titles that start with the query first", () => {
  assert.deepEqual(paths(matchingPages(pages, "acc")), paths([pages[0], pages[1]]))
  assert.deepEqual(paths(matchingPages(pages, "library")), ["/library/notes"])
})

test("completes the filter under the caret once", () => {
  assert.deepEqual(filterSuggestions("i", 1, ["note"], labels).map((item) => item.title), ["is:"])
  const [note] = filterSuggestions("plan is:n", 9, ["account", "note"], labels)
  assert.equal(note.query, "plan is:note")
  assert.equal(note.caret, 12)
  assert.equal(note.subtitle, "Notes")
  assert.deepEqual(filterSuggestions("is:note i", 9, ["note"], labels), [])
})

test("lists recent pages once, before the rest, including ones linked with filters", () => {
  const results = search("", {recentPages: ["/commercial/sales/accounts", "/gone"]})
  assert.deepEqual(paths(results), paths(pages))
  assert.equal(results[0].group, "recent")
})

test("shows records beside pages, and only records for their type filter", () => {
  const resources = [
    {type: "person", title: "Ada", path: "/people"},
    {type: "person", title: "Ada B", path: "/people"},
  ]
  assert.deepEqual(search("is:person ada", {resources}).map((result) => result.title), ["Ada", "Ada B"])
  assert.deepEqual(paths(search("is:page notes")), ["/library/notes"])
  assert.deepEqual(search("notes", {queryError: "Bad filter", resources}), [])
})

test("opens with Command or Control K only", () => {
  const key = (options) => searchShortcut({key: "k", target: {}, ...options})
  assert.ok(key({metaKey: true}) && key({ctrlKey: true}))
  assert.ok(!key({}) && !key({ctrlKey: true, shiftKey: true}))
})
