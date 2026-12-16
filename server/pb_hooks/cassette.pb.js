/// <reference path="../pb_data/types.d.ts" />

// Cassette's small additions to PocketBase. Handlers run in their own
// scope, so each repeats what it needs.

// Tells the app this is a Cassette server and which version of the
// schema it has (bump it with each migration the app depends on).
routerAdd("GET", "/api/cassette/info", (e) => {
  // boxArt: the server can make box art (see box_art.pb.js).
  const maker = $os.getenv("CASSETTE_BOX_ART");
  return e.json(200, { app: "cassette", schema: 1, boxArt: maker === "gemini" || maker === "openai" || maker === "a1111" });
});

// Uploads that were started and never finished keep their pieces for
// good otherwise. Once a day, one that has had nothing new for 14 days
// (CASSETTE_UPLOAD_DAYS) goes, pieces and all. A device that comes back
// to it starts the file again.
cronAdd("cassette-uploads", "17 3 * * *", () => {
  const set = $os.getenv("CASSETTE_UPLOAD_DAYS");
  const days = set === "" || isNaN(Number(set)) ? 14 : Number(set);
  const cutoff = new Date(Date.now() - days * 86400000).toISOString().replace("T", " ");
  const stale = $app.findRecordsByFilter("blobs", "complete = false && created < {:cutoff}", "created", 500, 0, { cutoff });
  for (const blob of stale) {
    const recent = $app.findRecordsByFilter("blob_chunks", "blob = {:id} && created >= {:cutoff}", "", 1, 0, { id: blob.id, cutoff });
    if (recent.length === 0) $app.delete(blob);
  }
});

// Numbers each change in the order the server stored it. Writes are one
// at a time, so max + 1 inside the saving transaction never repeats.
onRecordCreate((e) => {
  const row = new DynamicModel({ max: 0 });
  e.app.db().newQuery("SELECT COALESCE(MAX(seq), 0) AS max FROM changes").one(row);
  e.record.set("seq", row.max + 1);
  e.next();
}, "changes");
