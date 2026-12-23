import { encryptBackupArchive } from "./backup-archive.mjs";

const result = encryptBackupArchive({
  inputPath: process.env.MORT_BACKUP_ARCHIVE_INPUT,
  outputPath: process.env.MORT_BACKUP_ARCHIVE_OUTPUT,
  keyText: process.env.MORT_BACKUP_ENCRYPTION_KEY,
});
console.log(
  `[backup] AES-256-GCM envelope created; inputBytes=${result.inputBytes}; encryptedBytes=${result.encryptedBytes}; sha256=${result.sha256}`,
);
