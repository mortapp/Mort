import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const runner = readFileSync(
  new URL("./replica/build-and-test.sh", import.meta.url),
  "utf8",
);

test("replica startup and status failures retain actionable CLI diagnostics", () => {
  assert.match(runner, /if ! supabase start[\s\S]*?tail -80 "\$OUT\/start\.log" >&2[\s\S]*?exit 1/i);
  assert.match(runner, /if ! supabase status -o env[\s\S]*?tail -40 "\$OUT\/status\.log" >&2[\s\S]*?exit 1/i);
});
