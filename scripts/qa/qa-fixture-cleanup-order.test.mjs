import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const helper = readFileSync(new URL(
  "../feature-qa-helpers.mjs",
  import.meta.url,
), "utf8");
const cleanup = helper.slice(
  helper.indexOf("export async function cleanupQaRestrictedData"),
  helper.indexOf("async function withRateLimitRetry"),
);

test("QA teardown scopes marketplace cleanup to marked jobs owned by fixture accounts", () => {
  assert.match(cleanup, /job\.poster_id = any\(\$1::uuid\[\]\)/);
  assert.match(cleanup, /job\.is_test is true/);
  assert.match(cleanup, /job\.created_by_qa is true/);
});

test("QA teardown removes review and assignment dependencies before applications and jobs", () => {
  const conversations = cleanup.indexOf("delete from public.conversations\n         where job_id in (select id from qa_fixture_jobs)");
  const reviews = cleanup.indexOf('delete from public.reviews where job_id in (select id from qa_fixture_jobs)');
  const assignments = cleanup.indexOf('delete from public.job_assignments where job_id in (select id from qa_fixture_jobs)');
  const applications = cleanup.indexOf('delete from public.applications where job_id in (select id from qa_fixture_jobs)');
  const jobs = cleanup.indexOf('delete from public.jobs where id in (select id from qa_fixture_jobs)');
  assert.ok(conversations >= 0 && reviews > conversations && assignments > reviews && applications > assignments && jobs > applications);
  assert.doesNotMatch(cleanup, /set poster_id\s*=\s*null/i);
});
