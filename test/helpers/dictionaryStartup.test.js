const test = require("node:test");
const assert = require("node:assert/strict");

const load = () => import("../../src/helpers/dictionaryStartup.js");

test("startup prefers SQLite when the DB is ahead of the renderer cache (#1295)", async () => {
  const { chooseDictionaryStartupAction } = await load();
  const decision = chooseDictionaryStartupAction(
    ["LocalFlow", "Alice", "Bob"],
    ["LocalFlow"]
  );
  assert.equal(decision.action, "pull-db-to-local");
  assert.deepEqual(decision.words, ["LocalFlow", "Alice", "Bob"]);
});

test("startup pushes the renderer cache into an empty DB", async () => {
  const { chooseDictionaryStartupAction } = await load();
  const decision = chooseDictionaryStartupAction([], ["LocalFlow", "Alice"]);
  assert.equal(decision.action, "push-local-to-db");
  assert.deepEqual(decision.words, ["LocalFlow", "Alice"]);
});

test("startup is a no-op when both sides are empty", async () => {
  const { chooseDictionaryStartupAction } = await load();
  const decision = chooseDictionaryStartupAction([], []);
  assert.equal(decision.action, "noop");
  assert.deepEqual(decision.words, []);
});

test("startup still prefers DB when the renderer cache is empty", async () => {
  const { chooseDictionaryStartupAction } = await load();
  const decision = chooseDictionaryStartupAction(["LocalFlow", "Carol"], []);
  assert.equal(decision.action, "pull-db-to-local");
  assert.deepEqual(decision.words, ["LocalFlow", "Carol"]);
});
