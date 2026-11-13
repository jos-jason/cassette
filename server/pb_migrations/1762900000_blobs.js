/// <reference path="../pb_data/types.d.ts" />

// Audio and art files, stored as 8 MB chunks so uploads can resume
// (spike S4). A blob is content-addressed by the SHA-256 of the whole
// file and belongs to one user; its chunks are separate records, each
// holding one file. Nobody can see another user's blobs (D2).
migrate((app) => {
  const owned = "owner = @request.auth.id";
  const blobs = new Collection({
    type: "base",
    name: "blobs",
    listRule: owned,
    viewRule: owned,
    createRule: "@request.auth.id != '' && owner = @request.auth.id",
    updateRule: owned + " && @request.body.owner:isset = false && @request.body.sha256:isset = false",
    deleteRule: owned,
    fields: [
      { name: "owner", type: "relation", collectionId: "_pb_users_auth_", required: true, maxSelect: 1, cascadeDelete: true },
      { name: "sha256", type: "text", required: true, pattern: "^[0-9a-f]{64}$" },
      { name: "size", type: "number", required: true, min: 1, onlyInt: true },
      { name: "chunk_size", type: "number", required: true, min: 1, onlyInt: true },
      { name: "chunk_count", type: "number", required: true, min: 1, onlyInt: true },
      { name: "complete", type: "bool" },
      { name: "created", type: "autodate", onCreate: true },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true },
    ],
    indexes: ["CREATE UNIQUE INDEX idx_blobs_owner_sha ON blobs (owner, sha256)"],
  });
  app.save(blobs);

  const chunkOwned = "blob.owner = @request.auth.id";
  const chunks = new Collection({
    type: "base",
    name: "blob_chunks",
    listRule: chunkOwned,
    viewRule: chunkOwned,
    createRule: "@request.auth.id != '' && " + chunkOwned + " && blob.complete = false",
    updateRule: null, // chunks are write-once
    deleteRule: chunkOwned,
    fields: [
      { name: "blob", type: "relation", collectionId: blobs.id, required: true, maxSelect: 1, cascadeDelete: true },
      { name: "idx", type: "number", min: 0, onlyInt: true }, // not "required": PocketBase treats 0 as blank
      { name: "sha256", type: "text", required: true, pattern: "^[0-9a-f]{64}$" },
      // 8 MB chunks plus headroom. `protected` means downloads need a
      // short-lived file token, so a leaked URL doesn't expose audio.
      { name: "data", type: "file", required: true, maxSelect: 1, maxSize: 10 * 1024 * 1024, protected: true },
      { name: "created", type: "autodate", onCreate: true },
    ],
    indexes: ["CREATE UNIQUE INDEX idx_chunks_blob_idx ON blob_chunks (blob, idx)"],
  });
  app.save(chunks);
}, (app) => {
  app.delete(app.findCollectionByNameOrId("blob_chunks"));
  app.delete(app.findCollectionByNameOrId("blobs"));
});
