const test = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "../..");
const script = readFileSync(path.join(root, "resources/linux/after-install.sh"), "utf8");

// A stale name leaves chrome-sandbox without its setuid bit, so the app runs unsandboxed.
test("after-install.sh finds chrome-sandbox under the package's real name and folder", () => {
  const { name } = JSON.parse(readFileSync(path.join(root, "package.json"), "utf8"));
  const { productName } = JSON.parse(readFileSync(path.join(root, "electron-builder.json"), "utf8"));
  assert.match(script, new RegExp(`dpkg -L ${name} `));
  assert.ok(script.includes(`"/opt/${productName}/chrome-sandbox"`));
});
