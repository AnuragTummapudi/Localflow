const test = require("node:test");
const assert = require("node:assert/strict");
const { transcribeWithSarvam } = require("../../src/helpers/sarvamTranscription");

const AUDIO = Buffer.from("fake-audio-bytes");

function makeFetch(status, body) {
  const calls = [];
  const fetchImpl = async (url, init) => {
    calls.push({ url, init });
    return {
      ok: status >= 200 && status < 300,
      status,
      headers: new Headers(),
      json: async () => body,
      text: async () => JSON.stringify(body),
    };
  };
  return { fetchImpl, calls };
}

test("posts the clip and model to Dictate with the api-subscription-key header", async () => {
  const { fetchImpl, calls } = makeFetch(200, {
    transcript: "um hello there",
    text: "Hello there. ",
  });

  const result = await transcribeWithSarvam(
    { audioBuffer: AUDIO, durationSeconds: 4, apiKey: "test-secret" },
    fetchImpl
  );

  assert.equal(calls[0].url, "https://api.sarvam.ai/v2/dictate");
  assert.equal(calls[0].init.method, "POST");
  assert.deepEqual(calls[0].init.headers, { "api-subscription-key": "test-secret" });
  assert.equal(calls[0].init.redirect, "error");
  const form = calls[0].init.body;
  assert.equal(form.get("model"), "dictate-v1-2026-11-11");
  const file = form.get("file");
  assert.equal(file.name, "audio.webm");
  assert.equal(file.type, "audio/webm");
  assert.equal(Buffer.from(await file.arrayBuffer()).toString(), "fake-audio-bytes");
  assert.deepEqual(result, { text: "Hello there.", model: "dictate-v1-2026-11-11" });
});

test("a clip over 30 seconds is refused before any request", async () => {
  const { fetchImpl, calls } = makeFetch(200, { text: "never" });

  await assert.rejects(
    transcribeWithSarvam({ audioBuffer: AUDIO, durationSeconds: 31, apiKey: "k" }, fetchImpl),
    (error) => error.code === "AUDIO_TOO_LONG" && /30 seconds/.test(error.message)
  );
  assert.equal(calls.length, 0);

  await transcribeWithSarvam({ audioBuffer: AUDIO, durationSeconds: 30, apiKey: "k" }, fetchImpl);
  assert.equal(calls.length, 1, "exactly 30 seconds is allowed");
});

test("a missing key and a refused key are classified", async () => {
  await assert.rejects(
    transcribeWithSarvam({ audioBuffer: AUDIO, apiKey: " " }),
    (error) => error.code === "API_KEY_MISSING"
  );
  const { fetchImpl } = makeFetch(403, { error: { message: "Invalid API key" } });
  await assert.rejects(
    transcribeWithSarvam({ audioBuffer: AUDIO, apiKey: "bad" }, fetchImpl),
    (error) => error.code?.startsWith("PROVIDER_")
  );
});
