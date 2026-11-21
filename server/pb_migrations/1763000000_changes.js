/// <reference path="../pb_data/types.d.ts" />

// The change log that devices sync through (Phase 8). One record per
// change to one record of the library, as in the app's own change log;
// `seq` is given by pb_hooks/cassette.pb.js so devices can ask for
// "everything after N". Records are write-once: a device never edits or
// removes a change, it adds a newer one. Everyone sees only their own.
//
// Accounts are invite-only: nobody can register themselves, so the owner
// makes accounts in the admin UI.
migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  users.createRule = null;
  app.save(users);

  const owned = "owner = @request.auth.id";
  const changes = new Collection({
    type: "base",
    name: "changes",
    listRule: owned,
    viewRule: owned,
    createRule: "@request.auth.id != '' && owner = @request.auth.id && @request.body.seq:isset = false",
    updateRule: null,
    deleteRule: null,
    fields: [
      { name: "owner", type: "relation", collectionId: users.id, required: true, maxSelect: 1, cascadeDelete: true },
      { name: "device", type: "text", required: true, max: 64 },
      { name: "entity", type: "text", required: true, max: 64 },
      { name: "entity_id", type: "text", required: true, max: 256 },
      { name: "hlc", type: "text", required: true, max: 128 },
      { name: "fields", type: "json", maxSize: 1048576 },
      // Set by the server; not "required": the hook fills it in after the
      // request is checked.
      { name: "seq", type: "number", onlyInt: true },
      { name: "created", type: "autodate", onCreate: true },
    ],
    indexes: [
      "CREATE UNIQUE INDEX idx_changes_seq ON changes (seq)",
      "CREATE INDEX idx_changes_owner_seq ON changes (owner, seq)",
      // The same change sent twice (a lost response, then a retry) is
      // stored once.
      "CREATE UNIQUE INDEX idx_changes_once ON changes (owner, entity, entity_id, hlc)",
    ],
  });
  app.save(changes);

  // Sending a batch of changes at once, in one transaction.
  const settings = app.settings();
  settings.batch.enabled = true;
  settings.batch.maxRequests = 200;
  app.save(settings);
}, (app) => {
  app.delete(app.findCollectionByNameOrId("changes"));
  const users = app.findCollectionByNameOrId("users");
  users.createRule = "";
  app.save(users);
});
