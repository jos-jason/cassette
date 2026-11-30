/// <reference path="../pb_data/types.d.ts" />

// Sign-ins last 60 days, and the app renews its own each time it syncs,
// so only a device left unused that long has to sign in again.
migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  users.authToken.duration = 60 * 24 * 60 * 60;
  app.save(users);
}, (app) => {
  const users = app.findCollectionByNameOrId("users");
  users.authToken.duration = 7 * 24 * 60 * 60;
  app.save(users);
});
