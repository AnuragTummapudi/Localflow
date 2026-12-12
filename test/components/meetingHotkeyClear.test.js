const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const test = require("node:test");

test("Windows and Linux omit settings for inherited meeting and assistant shortcuts", () => {
  const settings = readFileSync(join(__dirname, "../../src/components/SettingsPage.tsx"), "utf8");

  assert.match(settings, /<HotkeyListInput\s+value=\{dictationKey\}/);
  assert.doesNotMatch(
    settings,
    /<HotkeyListInput\s+value=\{(?:meetingKey|voiceAgentKey|translationKey)\}/
  );
});
