import { createHash } from "node:crypto";
import { readFileSync, statSync, writeFileSync } from "node:fs";
import { basename } from "node:path";

import { encryptBackupEnvelope } from "./backup-envelope.mjs";

export const PRODUCTION_PROJECT_REF = "jxbnrkasktbhtiujkhay";
export const MAX_BACKUP_ARCHIVE_BYTES = 512 * 1024 * 1024;

export function encryptBackupArchive({
  inputPath,
  outputPath,
  keyText,
  projectRef = PRODUCTION_PROJECT_REF,
  kind = "production-archive",
  maxBytes = MAX_BACKUP_ARCHIVE_BYTES,
}) {
  if (!inputPath || !outputPath || inputPath === outputPath) {
    throw new Error("backup_archive_paths_invalid");
  }
  if (projectRef !== PRODUCTION_PROJECT_REF) {
    throw new Error("backup_archive_target_not_authoritative_production");
  }
  const size = statSync(inputPath).size;
  if (size <= 0 || size > maxBytes) {
    throw new Error("backup_archive_size_out_of_bounds");
  }
  const plaintext = readFileSync(inputPath);
  const envelope = encryptBackupEnvelope({
    projectRef,
    kind,
    plaintext,
    keyText,
  });
  writeFileSync(outputPath, envelope, { encoding: "utf8", mode: 0o600 });
  const sha256 = createHash("sha256").update(envelope).digest("hex");
  writeFileSync(
    `${outputPath}.sha256`,
    `${sha256}  ${basename(outputPath)}\\n`,
    { encoding: "utf8", mode: 0o600 },
  );
  return { inputBytes: size, encryptedBytes: envelope.length, sha256 };
}
