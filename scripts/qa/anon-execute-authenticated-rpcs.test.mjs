import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const migration = readFileSync(fileURLToPath(new URL(
  '../../supabase/migrations/20261206235800_revoke_anon_execute_authenticated_rpcs.sql',
  import.meta.url,
)), 'utf8');

const protectedFunctions = [
  ['mort_security_self_check', ''],
  ['open_dispute_v1', 'uuid, text, text'],
  ['resolve_dispute_v1', 'uuid, text, text'],
  ['submit_evidence_v1', 'text, text, bigint, uuid, uuid, text, text'],
  ['submit_review_v1', 'uuid, integer'],
  ['submit_role_request_v1', 'text'],
];

test('anonymous EXECUTE is revoked from authenticated-only SECURITY DEFINER RPCs', () => {
  for (const [name, args] of protectedFunctions) {
    const signature = 'public.' + name + '(' + args + ')';
    const escaped = signature.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    assert.match(
      migration,
      new RegExp('REVOKE ALL ON FUNCTION ' + escaped + '\\s+FROM PUBLIC, anon\\s*;', 'i'),
      'missing PUBLIC/anon revoke for ' + signature,
    );
    assert.match(
      migration,
      new RegExp('GRANT EXECUTE ON FUNCTION ' + escaped + '\\s+TO authenticated(?:, service_role)?\\s*;', 'i'),
      'missing authenticated grant for ' + signature,
    );
  }
});

test('the anonymous deletion receipt remains a narrow capability-token endpoint', () => {
  assert.doesNotMatch(migration, /get_account_deletion_receipt_status/i);
  assert.match(migration, /256-bit receipt secret/i);
});
