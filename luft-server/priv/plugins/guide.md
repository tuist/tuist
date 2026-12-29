# Writing a Luft plugin

A plugin stores records, runs Lua on the server to change them, and draws native screens. `publish_plugin` takes these parts:

- `app`: the contract. Collections say what is stored; actions say what people can do.
- `logic`: Lua with one function per action.
- `tests`: Lua that calls the actions on made-up records.
- `screen`: TSX, optional. Without it Luft draws the records and a form for each action.
- `migration`: Lua, only when stored records don't fit the new contract.

A plugin can use only its own records. It cannot reach the network, files, secrets, other plugins or the rest of Luft, run on a schedule, or send notifications. When a request needs one of those, say so before building the rest.

## app

```json
{
  "collections": [
    {
      "name": "tickets",
      "title": "Tickets",
      "fields": [
        { "name": "title", "title": "Title", "type": "string", "required": true },
        { "name": "status", "title": "Status", "type": "enum", "values": ["open", "closed"], "default": "open" },
        { "name": "due", "title": "Due", "type": "date" }
      ]
    }
  ],
  "actions": [
    {
      "name": "create",
      "title": "Create ticket",
      "input": [{ "name": "title", "title": "Title", "type": "string", "required": true }]
    },
    { "name": "close", "title": "Close", "record": "tickets" },
    { "name": "remove", "title": "Delete", "record": "tickets", "destructive": true }
  ]
}
```

Names use lowercase letters, digits and underscores. Titles are what people read. People see collections, fields and actions in the order you list them, and the plugin opens on the first collection.

Field types:

- `string`: one line, up to 1,000 bytes.
- `text`: several lines, up to 16 KB.
- `integer`, `number`, `boolean`.
- `date`: `"2026-01-31"`.
- `enum`: one of `values`.
- `reference`: the id of a record in `collection`. A record that others refer to can't be deleted.

A field may set `required` and `default`. Every record also has `id`, `revision`, `created_at` and `updated_at`, which Luft sets.

An action with `record` runs on one record of that collection and gets its `id` in the input. Mark an action `destructive` when it deletes or can't be undone; Luft then asks the person first.

A record holds up to 32 KB and a collection up to 1,000 records.

## logic

```lua
function actions.create(input)
  return luft.create("tickets", { title = input.title })
end

function actions.close(input)
  return luft.update("tickets", input.id, { status = "closed" })
end

function actions.remove(input)
  luft.delete("tickets", input.id)
end
```

Lua 5.3 with these functions:

- `luft.get(collection, id)`: the record, or nil.
- `luft.list(collection, options)`: records, newest first. Options are `where` (exact values), `search`, `sort` (`"due"`, or `"-due"` for descending), `limit` (50 unless set, at most 200) and `offset`.
- `luft.create(collection, values)`: the new record.
- `luft.update(collection, id, values, cleared)`: the changed record. Fields you leave out stay; `cleared` lists field names to empty.
- `luft.delete(collection, id)`: whether there was one.
- `luft.now`, `luft.today`, `luft.user_id`: when the action runs and who runs it.
- `luft.supports(name)`: whether this Luft has a function.

An input someone leaves empty is missing from `input`. An action that edits a record must clear it, or the old value stays:

```lua
function actions.edit(input)
  local cleared = {}
  if input.due == nil then cleared[1] = "due" end
  return luft.update("tickets", input.id, { title = input.title, due = input.due }, cleared)
end
```

Input and records are already checked against the contract. Refuse anything else with `error("The ticket is already closed.", 0)`; the person reads that sentence, and none of the action's changes are kept. An action may run again when someone else writes at the same time, so take the time from `luft.now` and don't use `math.random`.

## tests

```lua
function tests.closes_a_ticket()
  local ticket = actions.create({ title = "Login broken" })
  actions.close({ id = ticket.id })
  assert(luft.get("tickets", ticket.id).status == "closed")
end
```

Each test starts without records. Cover every action, and each refusal with `pcall`.

## Changing a published plugin

Start from `read_plugin` and send the whole new version. Luft fills new fields that have a default and leaves other optional ones empty.

- To rename a field, give the new one `"was": "old_name"`. Keep `was` in later versions.
- Leaving out a field or collection, or emptying a field in a migration, removes its data. The person sees how much before agreeing.
- When stored values must change, write a migration. It gets each record with its old fields and returns the new one:

```lua
function migrate.tickets(record)
  record.urgent = record.title:lower():find("outage", 1, true) ~= nil
  return record
end
```

## screen

```tsx
import { screens, open, back, record, Page, Section, RecordList, ActionForm, ActionButton, Body, Badge } from "./luft";

function Home() {
  return (
    <Page title="Support">
      <RecordList
        collection="tickets"
        options={() => ({ where: { status: "open" } })}
        row={(t) => ({ title: t.title, trailing: t.due })}
        press={(t) => open("ticket", { id: t.id })}
        empty="No open tickets."
      />
      <Section title="New ticket">
        <ActionForm action="create" />
      </Section>
    </Page>
  );
}

function Ticket(props: { id: string }) {
  const ticket = record("tickets", props.id);
  return (
    <Page title="Ticket">
      {ticket() ? (
        <Section title={ticket()!.title}>
          <Badge>{ticket()!.status}</Badge>
          <ActionButton action="close" record={ticket()!} prominent />
          <ActionButton action="remove" record={ticket()!} then={back} />
        </Section>
      ) : (
        <Body>This ticket is gone.</Body>
      )}
    </Page>
  );
}

screens({ home: Home, ticket: Ticket });
```

Import only from `"./luft"`, and end with `screens({ home: ... })`. There are no class or style props. Lists and records reload after every action.

- Screens: `Page` (title; `home` shows the plugin's name instead), `Section` (title), `open(name, params)`, `back()`.
- Data: `RecordList` (collection, options, row, press, empty), `records(collection, () => options)` with `items()`, `total()`, `loading()` and `error()`, and `record(collection, id)`. Options are those of `luft.list`.
- Actions: `ActionForm` (action, record, values, then), `ActionButton` (action, record, input, prominent, then), `act(name, input)`.
- Layout and text: `VStack`, `HStack` (gap: tight, normal or loose; grow), `Spacer`, `Divider`, `Title`, `Body`, `Caption`, `Row` (title, detail, trailing), `Badge` (tone: neutral, accent or danger), `Stat` (label, value, detail), `Meter` (label, value from 0 to 1, trailing).
- `signal(value)` holds state: read it with `x()`, set it with `x.set(next)`.
- `supports(name)`: whether the app showing the screen has a component.

The iPhone app draws this screen. Other Luft apps show the records and action forms, so keep every task possible through actions alone.
