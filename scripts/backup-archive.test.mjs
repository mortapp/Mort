import assert from "node:assert/strict";
import test from "node:test";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { fileURLToPath } from "node:url";

import { decryptBackupEnvelope } from "./backup-envelope.mjs";
import { encryptBackupArchive } from "./backup-archive.mjs";

const keyText = Buffer.alloc(32, 19).toString("base64");

test("backup archive is authenticated, target-bound, and checksum-addressed", () => {
  const dir = mkdtempSync(join(tmpdir(), "mort-backup-test-"));
  try {
    const inputPath = join(dir, "backup.tar.gz");
    const outputPath = join(dir, "backup.tar.gz.enc");
    const plaintext = Buffer.from("synthetic backup payload");
    writeFileSync(inputPath, plaintext);
    const result = encryptBackupArchive({ inputPath, outputPath, keyText });
    const envelope = readFileSync(outputPath);
    assert.deepEqual(
      decryptBackupEnvelope({
        envelope,
        keyText,
        expectedProjectRef: "jxbnrkasktbhtiujkhay",
        expectedKind: "production-archive",
      }),
      plaintext,
    );
    assert.equal(result.inputBytes, plaintext.length);
    assert.match(readFileSync(`${outputPath}.sha256`, "utf8"), /^[a-f0-9]{64}  backup\.tar\.gz\.enc\n$/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});


test("decryption CLI verifies the encrypted checksum and writes only authenticated plaintext", () => {
  const dir = mkdtempSync(join(tmpdir(), "mort-backup-test-"));
  try {
    const inputPath = join(dir, "backup.tar.gz");
    const encryptedPath = join(dir, "backup.tar.gz.enc");
    const outputPath = join(dir, "restored.tar.gz");
    const plaintext = Buffer.from("synthetic restore payload");
    writeFileSync(inputPath, plaintext);
    encryptBackupArchive({ inputPath, outputPath: encryptedPath, keyText });

    const cli = fileURLToPath(new URL("./decrypt-backup-archive.mjs", import.meta.url));
    const run = spawnSync(process.execPath, [cli], {
      encoding: "utf8",
      env: {
        ...process.env,
        MORT_BACKUP_ARCHIVE_INPUT: encryptedPath,
        MORT_BACKUP_ARCHIVE_OUTPUT: outputPath,
        MORT_BACKUP_ENCRYPTION_KEY: keyText,
      },
    });
    assert.equal(run.status, 0, run.stderr);
    assert.deepEqual(readFileSync(outputPath), plaintext);

    writeFileSync(`${encryptedPath}.sha256`, `0`.repeat(64) + "  backup.tar.gz.enc\\n");
    const rejectedOutput = join(dir, "must-not-exist.tar.gz");
    const rejected = spawnSync(process.execPath, [cli], {
      encoding: "utf8",
      env: {
        ...process.env,
        MORT_BACKUP_ARCHIVE_INPUT: encryptedPath,
        MORT_BACKUP_ARCHIVE_OUTPUT: rejectedOutput,
        MORT_BACKUP_ENCRYPTION_KEY: keyText,
      },
    });
    assert.notEqual(rejected.status, 0);
    assert.equal(existsSync(rejectedOutput), false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("backup archive refuses non-production targets and oversized inputs", () => {
  const dir = mkdtempSync(join(tmpdir(), "mort-backup-test-"));
  try {
    const inputPath = join(dir, "backup.tar.gz");
    writeFileSync(inputPath, "payload");
    assert.throws(
      () => encryptBackupArchive({
        inputPath,
        outputPath: join(dir, "bad.enc"),
        keyText,
        projectRef: "ckcxakhxqlkhppsxxjhv",
      }),
      /backup_archive_target_not_authoritative_production/,
    );
    assert.throws(
      () => encryptBackupArchive({
        inputPath,
        outputPath: join(dir, "large.enc"),
        keyText,
        maxBytes: 2,
      }),
      /backup_archive_size_out_of_bounds/,
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("backup workflow keeps scheduled runs metadata-only and uses AES-GCM", () => {
  const workflow = readFileSync(
    new URL("../.github/workflows/mort-backup-metadata.yml", import.meta.url),
    "utf8",
  );
  assert.match(workflow, /include_feature_data:[\s\S]*default: false/);
  assert.match(
    workflow,
    /github\.event_name == 'workflow_dispatch' && inputs\.include_feature_data == true/,
  );
  assert.match(workflow, /MORT_BACKUP_ENCRYPTION_KEY/);
  assert.match(workflow, /node scripts\/encrypt-backup-archive\.mjs/);
  assert.doesNotMatch(workflow, /openssl enc -aes-256-cbc/);
});
