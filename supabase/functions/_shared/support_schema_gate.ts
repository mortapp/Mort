export function isSupportSchemaReady(value: string | undefined): boolean {
  return value?.trim().toLowerCase() === "true";
}

export function supportUnavailablePayload() {
  return {
    ok: false,
    code: "support_temporarily_unavailable",
    contact_email: "support@mortapp.org",
  };
}
