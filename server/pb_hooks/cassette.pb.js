/// <reference path="../pb_data/types.d.ts" />

// Cassette's small additions to PocketBase. Handlers run in their own
// scope, so each repeats what it needs.

// Tells the app this is a Cassette server and which version of the
// schema it has (bump it with each migration the app depends on).
routerAdd("GET", "/api/cassette/info", (e) => {
  return e.json(200, { app: "cassette", schema: 1 });
});

// Numbers each change in the order the server stored it. Writes are one
// at a time, so max + 1 inside the saving transaction never repeats.
onRecordCreate((e) => {
  const row = new DynamicModel({ max: 0 });
  e.app.db().newQuery("SELECT COALESCE(MAX(seq), 0) AS max FROM changes").one(row);
  e.record.set("seq", row.max + 1);
  e.next();
}, "changes");
