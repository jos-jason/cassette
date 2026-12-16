/// <reference path="../pb_data/types.d.ts" />

// Makes box art for the app, so each device needs only its sync sign-in.
// Which maker it calls is set in the server's .env (see README.md):
//
//   CASSETTE_BOX_ART=gemini   plus CASSETTE_GEMINI_KEY
//   CASSETTE_BOX_ART=openai   plus CASSETTE_IMAGE_URL (an OpenAI-style
//                             images API: LocalAI, Open WebUI and others)
//   CASSETTE_BOX_ART=a1111    plus CASSETTE_IMAGE_URL (AUTOMATIC1111 / Forge)
//
// With none set, the route answers 501 and /api/cassette/info says
// boxArt: false, so the app keeps using a key on the device.
//
// POST /api/cassette/box-art {prompt} (signed in) -> {image: <base64>}
// Handlers run in their own scope, so this one holds everything it needs.
routerAdd("POST", "/api/cassette/box-art", (e) => {
  const env = (name) => $os.getenv(name);
  const maker = env("CASSETTE_BOX_ART");
  const fail = (status, code, message) => e.json(status, { code, message });

  if (maker !== "gemini" && maker !== "openai" && maker !== "a1111") {
    return fail(501, "not_set_up", "This server isn't set up to make box art.");
  }

  const body = new DynamicModel({ prompt: "" });
  e.bindBody(body);
  const prompt = String(body.prompt || "").trim();
  if (prompt === "") return fail(400, "no_prompt", "Write a prompt first.");
  if (prompt.length > 2000) return fail(400, "long_prompt", "That prompt is too long.");

  // A few pictures a minute for each account, so a signed-in device can't
  // run up the bill by accident. CASSETTE_BOX_ART_PER_MINUTE changes it.
  const set = env("CASSETTE_BOX_ART_PER_MINUTE");
  const limit = set === "" || isNaN(Number(set)) ? 4 : Number(set);
  const key = "box_art_" + e.auth.id;
  const now = Date.now();
  const recent = (($app.store().get(key) || []).filter((t) => now - t < 60000));
  if (recent.length >= limit) return fail(429, "too_many", "Too many pictures just now. Wait a minute.");
  $app.store().set(key, recent.concat([now]));

  const size = (env("CASSETTE_IMAGE_SIZE") || "1408x256").split("x").map((n) => Number(n));
  const width = size[0] > 0 ? size[0] : 1408;
  const height = size[1] > 0 ? size[1] : 256;
  const base = env("CASSETTE_IMAGE_URL").replace(/\/+$/, "");
  const token = env("CASSETTE_IMAGE_TOKEN");

  // Standard base64 for a basic login (no btoa here).
  const b64 = (text) => {
    const chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    const bytes = unescape(encodeURIComponent(text)).split("").map((c) => c.charCodeAt(0));
    let out = "";
    for (let i = 0; i < bytes.length; i += 3) {
      const n = (bytes[i] << 16) | ((bytes[i + 1] || 0) << 8) | (bytes[i + 2] || 0);
      out += chars[(n >> 18) & 63] + chars[(n >> 12) & 63];
      out += i + 1 < bytes.length ? chars[(n >> 6) & 63] : "=";
      out += i + 2 < bytes.length ? chars[n & 63] : "=";
    }
    return out;
  };

  const headers = { "content-type": "application/json" };
  let url = "";
  let payload = {};
  if (maker === "gemini") {
    if (env("CASSETTE_GEMINI_KEY") === "") return fail(501, "not_set_up", "The server has no Gemini key.");
    const model = env("CASSETTE_GEMINI_MODEL") || "gemini-3.1-flash-image";
    url = "https://generativelanguage.googleapis.com/v1beta/models/" + model + ":generateContent";
    headers["x-goog-api-key"] = env("CASSETTE_GEMINI_KEY");
    payload = {
      contents: [{ parts: [{ text: prompt }] }],
      generationConfig: { responseModalities: ["IMAGE"], imageConfig: { aspectRatio: "8:1" } },
    };
  } else {
    if (base === "") return fail(501, "not_set_up", "The server has no image server address.");
    if (token !== "") headers["authorization"] = "Bearer " + token;
    else if (env("CASSETTE_IMAGE_USER") !== "") headers["authorization"] = "Basic " + b64(env("CASSETTE_IMAGE_USER") + ":" + env("CASSETTE_IMAGE_PASSWORD"));
    if (maker === "openai") {
      url = base + "/v1/images/generations";
      payload = { prompt, n: 1, size: width + "x" + height, response_format: "b64_json" };
      if (env("CASSETTE_IMAGE_MODEL") !== "") payload.model = env("CASSETTE_IMAGE_MODEL");
    } else {
      url = base + "/sdapi/v1/txt2img";
      payload = { prompt, width, height, steps: 25 };
      if (env("CASSETTE_IMAGE_MODEL") !== "") payload.override_settings = { sd_model_checkpoint: env("CASSETTE_IMAGE_MODEL") };
    }
  }

  let res;
  try {
    res = $http.send({ url, method: "POST", headers, body: JSON.stringify(payload), timeout: 180 });
  } catch (err) {
    return fail(502, "unreachable", "The server couldn't reach the image maker.");
  }
  if (res.statusCode === 401 || res.statusCode === 403) return fail(502, "maker_login", "The image maker refused the server's login.");
  if (res.statusCode === 429) return fail(502, "maker_quota", "The image maker is out of quota or busy. Try again later.");
  if (res.statusCode !== 200) return fail(502, "maker_error", "The image maker answered " + res.statusCode + ".");

  const json = res.json || {};
  let image = "";
  if (maker === "gemini") {
    if (json.promptFeedback && json.promptFeedback.blockReason) return fail(422, "blocked", "The image maker wouldn't make a picture from that prompt.");
    for (const c of json.candidates || []) {
      for (const part of (c.content && c.content.parts) || []) {
        const data = part.inlineData || part.inline_data;
        if (data && data.data) image = data.data;
      }
    }
  } else if (maker === "openai") {
    image = json.data && json.data[0] && json.data[0].b64_json ? json.data[0].b64_json : "";
  } else {
    image = json.images && json.images[0] ? json.images[0] : "";
  }
  if (image === "") return fail(502, "no_image", "The image maker answered without a picture.");
  return e.json(200, { image });
}, $apis.requireAuth("users"));
