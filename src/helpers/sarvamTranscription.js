const { net } = require("electron");
const debugLogger = require("./debugLogger");
const {
  PROVIDER_ERROR_CODES,
  providerHttpError,
  providerError,
  redactProviderBody,
} = require("./providerHttpErrors");

// Sarvam Dictate (Saaras transcription plus Sarvam's cleanup in one call) is not
// OpenAI-compatible: it authenticates with api-subscription-key, so it is proxied through main.
const SARVAM_DICTATE_URL = "https://api.sarvam.ai/v2/dictate";
const DEFAULT_MODEL = "dictate-v1-2026-11-11";
// The synchronous Dictate endpoint refuses longer clips, so they are stopped before upload.
const SARVAM_MAX_CLIP_SECONDS = 30;
const CLIP_TOO_LONG_MESSAGE =
  "Sarvam Dictate accepts up to 30 seconds per dictation. Try a shorter recording.";

async function transcribeWithSarvam(
  { audioBuffer, model, fileName, contentType, durationSeconds, apiKey, signal },
  fetchImpl
) {
  if (!apiKey?.trim()) {
    throw providerError(PROVIDER_ERROR_CODES.KEY_MISSING, {
      provider: "Sarvam",
      surface: "transcription",
    });
  }
  if (Number.isFinite(durationSeconds) && durationSeconds > SARVAM_MAX_CLIP_SECONDS) {
    throw Object.assign(new Error(CLIP_TOO_LONG_MESSAGE), { code: "AUDIO_TOO_LONG" });
  }

  const resolvedModel = model || DEFAULT_MODEL;
  const buffer = Buffer.isBuffer(audioBuffer) ? audioBuffer : Buffer.from(audioBuffer);
  debugLogger.debug(
    "Sarvam dictation starting",
    { model: resolvedModel, audioBytes: buffer.byteLength, durationSeconds },
    "transcription"
  );

  signal?.throwIfAborted();
  const formData = new FormData();
  formData.append("model", resolvedModel);
  formData.append(
    "file",
    new Blob([buffer], { type: contentType || "audio/webm" }),
    fileName || "audio.webm"
  );
  const doFetch = fetchImpl || ((url, init) => net.fetch(url, init));
  const response = await doFetch(SARVAM_DICTATE_URL, {
    method: "POST",
    headers: { "api-subscription-key": apiKey },
    body: formData,
    // A followed redirect would carry the key and the recording to another host.
    redirect: "error",
    ...(signal ? { signal } : {}),
  });

  if (!response.ok) {
    const errorText = await response.text().catch((error) => {
      if (error.name === "AbortError") throw error;
      return "";
    });
    signal?.throwIfAborted();
    debugLogger.warn("Sarvam transcription failed", {
      status: response.status,
      body: redactProviderBody(errorText),
    });
    throw providerHttpError({
      provider: "Sarvam",
      model: resolvedModel,
      status: response.status,
      body: errorText,
      headers: response.headers,
      surface: "transcription",
    });
  }

  const data = await response.json().catch((error) => {
    if (error instanceof SyntaxError) return null;
    throw error;
  });
  // `text` is the cleaned dictation; `transcript` is the raw one. The Mac app pastes `text`.
  if (typeof data?.text !== "string") {
    throw providerError(PROVIDER_ERROR_CODES.ERROR, {
      provider: "Sarvam",
      surface: "transcription",
      technicalDetails: { underlyingError: "Expected a JSON response with a text field." },
    });
  }
  return { text: data.text.trim(), model: resolvedModel };
}

module.exports = {
  transcribeWithSarvam,
  SARVAM_DICTATE_URL,
  SARVAM_MAX_CLIP_SECONDS,
  CLIP_TOO_LONG_MESSAGE,
};
