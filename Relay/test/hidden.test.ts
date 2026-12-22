import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { test } from "node:test";
import { isHidden, parseFeatures, readFeatures } from "../src/hidden.js";

const fixtures = path.resolve(import.meta.dirname, "../../test/fixtures");

test("hidden paths are the trash and Perch's own folder, at the root only", () => {
  assert.equal(isHidden(".trash/2026-12-16 164830 me/Personal/Note.md"), true);
  assert.equal(isHidden(".perch/features.json"), true);
  assert.equal(isHidden("/.trash/x.md"), true);
  assert.equal(isHidden("Personal/.trash/x.md"), false);
  assert.equal(isHidden(".attachments/abc.png"), false);
  assert.equal(isHidden(".trashcan/x.md"), false);
  assert.equal(isHidden("Personal/Note.md"), false);
});

test("the feature switch is off unless the file says true", async () => {
  assert.deepEqual(parseFeatures(undefined), { trash: false, move: false });
  assert.deepEqual(parseFeatures("not json"), { trash: false, move: false });
  assert.deepEqual(parseFeatures("[true]"), { trash: false, move: false });
  assert.deepEqual(parseFeatures('{"trash": true}'), { trash: true, move: false });
  assert.deepEqual(parseFeatures('{"trash": "yes", "move": true}'), { trash: false, move: true });

  const root = mkdtempSync(path.join(tmpdir(), "features-"));
  try {
    assert.deepEqual(await readFeatures(root), { trash: false, move: false });
    mkdirSync(path.join(root, ".perch"));
    writeFileSync(path.join(root, ".perch/features.json"), '{\n  "trash": true,\n  "move": true\n}\n');
    assert.deepEqual(await readFeatures(root), { trash: true, move: true });
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("the link rules fixture parses and has every section", () => {
  const rules = JSON.parse(readFileSync(path.join(fixtures, "link-rules.json"), "utf8"));
  for (const key of ["notebook", "parse", "resolve", "backlinks", "move"]) assert.ok(rules[key], key);
});
