import { createHash } from "node:crypto";
import { existsSync, readFileSync, statSync, writeFileSync } from "node:fs";

import {
  MAX_BACKUP_ARCHIVE_BYTES,
  PRODUCTION_PROJECT_REF,
} from "./backup-archive.mjs";
import { decryptBackupEnvelope } from "./backup-envelope.mjs";

const inputPath = process.env.MORT_BACKUP_ARCHIVE_INPUT;
const outputPath = process.env.MORT_BACKUP_ARCHIVE_OUTPUT;
const keyText = process.env.MORT_BACKUP_ENCRYPTION_KEY;

if (!inputPath || !outputPath || inputPath === outputPath) {
  throw new Error("backup_archive_paths_invalid");
}
if (existsSync(outputPath)) {
  throw new Error("backup_archive_output_exists");
}
const encryptedSize = statSync(inputPath).size;
if (encryptedSize <= 0 || encryptedSize > MAX_BACKUP_ARCHIVE_BYTES * 2) {
  throw new Error("backup_encrypted_archive_size_out_of_bounds");
}

const envelope = readFileSync(inputPath);
const encryptedSha256 = createHash("sha256").update(envelope).digest("hex");
const sidecarPath = inputPath + ".sha256";
if (existsSync(sidecarPath)) {
  const sidecar = readFileSync(sidecarPath, "utf8").trim();
  const expected = sidecar.split(/\s+/u)[0];
  if (!/^[a-f0-9]{64}$/u.test(expected) || expected !== encryptedSha256) {
    throw new Error("backup_encrypted_archive_checksum_mismatch");
  }
}

const plaintext = decryptBackupEnvelope({
  envelope,
  keyText,
  expectedProjectRef: PRODUCTION_PROJECT_REF,
  expectedKind: "production-archive",
});
writeFileSync(outputPath, plaintext, { mode: 0o600 });
const plaintextSha256 = createHash("sha256").update(plaintext).digest("hex");
console.log(
  "[backup] authenticated archive decrypted; bytes=" +
    plaintext.length + "; sha256=" + plaintextSha256,
);
