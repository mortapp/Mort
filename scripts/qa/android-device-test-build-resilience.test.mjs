import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const helper = read("../Invoke-FlutterAndroidBuild.ps1");
const qaBuild = read("../build-android-device-test-apk.ps1");
const prodBuild = read("../build-android-prod-device-test-apk.ps1");
const workflow = read("../../.github/workflows/mort-ci.yml");

test("Android debug APK build retries only transient dependency repository failures", () => {
  assert.match(helper, /HTTP\\s\*\(429\|502\|503\|504\)/i);
  assert.match(helper, /MaxAttempts = 4/);
  assert.match(helper, /Start-Sleep -Seconds/);
  assert.match(helper, /15 \* \[Math\]::Pow\(2, \$attempt - 1\)/);
  assert.match(helper, /if \(-not \$transientRepositoryFailure\)/);
});

test("both device-test scripts use the shared retry helper and build debug APKs only", () => {
  for (const script of [qaBuild, prodBuild]) {
    assert.match(script, /Invoke-FlutterAndroidBuild/);
    assert.match(script, /@\('build', 'apk', '--debug'\)/);
    assert.doesNotMatch(script, /bundleRelease|app-release\.aab|app-release\.apk/i);
  }
});

test("CI caches Gradle dependencies for both device-test APK jobs", () => {
  assert.equal((workflow.match(/uses: gradle\/actions\/setup-gradle@v4/g) ?? []).length, 2);
  assert.match(workflow, /android-device-test-apk:/);
  assert.match(workflow, /android-prod-device-test-apk:/);
});
