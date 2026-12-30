// Unit tests for Linux IPA Inspection artifact resolution (workflow_run, workflow_dispatch, push/PR).
import assert from 'node:assert/strict';
import test from 'node:test';
import { formatGithubOutputs, resolveIpaArtifact } from '../scripts/resolve-ipa-artifact.mjs';

const REPO = 'nickweseman/lift_log_native';

function makeArtifact({
  id,
  name,
  runId,
  branch = 'master',
  sha = '375f197509615f1cf2078fb6369da3de4204e04c',
  expired = false,
  createdAt = '2026-12-30T00:09:21Z',
}) {
  return {
    id,
    name,
    expired,
    created_at: createdAt,
    workflow_run: {
      id: runId,
      head_branch: branch,
      head_sha: sha,
    },
  };
}

test('workflow_run skips cleanly when triggering iOS run has no LiftLog-ipa artifact', () => {
  const result = resolveIpaArtifact({
    repo: REPO,
    eventName: 'workflow_run',
    workflowRunId: '52639614738',
    workflowRunBranch: 'mc/issue-4',
    workflowRunSha: 'bf5080355208aa0551c45471bc3225c1ef67028c',
    workflowRunConclusion: 'failure',
    fetchRunArtifacts: (runId) => {
      assert.equal(runId, '52639614738');
      return [
        makeArtifact({
          id: 18196287684,
          name: 'phone-simulator',
          runId: 52639614738,
          branch: 'mc/issue-4',
          sha: 'bf5080355208aa0551c45471bc3225c1ef67028c',
        }),
      ];
    },
    fetchRepoArtifacts: () => {
      throw new Error('workflow_run should query run artifacts directly');
    },
  });

  assert.equal(result.found, 'false');
  assert.equal(result.run_id, '52639614738');
  assert.equal(result.run_url, `https://github.com/${REPO}/actions/runs/52639614738`);
  assert.equal(result.head_branch, 'mc/issue-4');
  assert.equal(result.head_sha, 'bf50803');
  assert.match(result.skip_reason, /did not upload a non-expired LiftLog-ipa artifact/);
  assert.match(result.skip_reason, /conclusion: failure/);
  assert.match(result.skip_reason, /available artifacts: phone-simulator/);
});

test('workflow_run skips cleanly when triggering iOS run uploaded zero artifacts or only expired LiftLog-ipa', () => {
  const empty = resolveIpaArtifact({
    repo: REPO,
    eventName: 'workflow_run',
    workflowRunId: '52637344670',
    workflowRunBranch: 'mc/issue-4',
    workflowRunSha: 'f381010aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    workflowRunConclusion: 'cancelled',
    fetchRunArtifacts: () => [],
    fetchRepoArtifacts: () => [],
  });

  assert.equal(empty.found, 'false');
  assert.equal(empty.head_branch, 'mc/issue-4');
  assert.equal(empty.head_sha, 'f381010');
  assert.match(empty.skip_reason, /conclusion: cancelled/);
  assert.match(empty.skip_reason, /no artifacts uploaded/);

  const expired = resolveIpaArtifact({
    repo: REPO,
    eventName: 'workflow_run',
    workflowRunId: '52559584320',
    workflowRunBranch: 'master',
    workflowRunSha: '2292375aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    fetchRunArtifacts: () => [
      makeArtifact({ id: 1, name: 'LiftLog-ipa', runId: 52559584320, expired: true }),
    ],
    fetchRepoArtifacts: () => [],
  });

  assert.equal(expired.found, 'false');
  assert.match(expired.skip_reason, /LiftLog-ipa artifact has expired/);
});

test('workflow_run resolves both full and phone-only artifacts when present', () => {
  const result = resolveIpaArtifact({
    repo: REPO,
    eventName: 'workflow_run',
    workflowRunId: '52641221833',
    workflowRunConclusion: 'failure',
    fetchRunArtifacts: (runId) => {
      assert.equal(runId, '52641221833');
      return [
        makeArtifact({ id: 18198295839, name: 'phone-simulator', runId: 52641221833 }),
        makeArtifact({ id: 18195933883, name: 'LiftLog-ipa', runId: 52641221833 }),
        makeArtifact({ id: 18195537996, name: 'LiftLog-phone-only', runId: 52641221833 }),
      ];
    },
    fetchRepoArtifacts: () => {
      throw new Error('workflow_run should not scan repo-wide artifacts');
    },
  });

  assert.equal(result.found, 'true');
  assert.equal(result.run_id, '52641221833');
  assert.equal(result.artifact_id, '18195933883');
  assert.equal(result.phone_only_artifact_id, '18195537996');
  assert.equal(result.head_branch, 'master');
  assert.equal(result.head_sha, '375f197');
  assert.equal(result.skip_reason, '');
});

test('workflow_dispatch with explicit run_id skips cleanly when no IPA artifact exists and resolves when present', () => {
  const skipped = resolveIpaArtifact({
    repo: REPO,
    eventName: 'workflow_dispatch',
    inputRunId: '52639614738',
    fetchRunArtifacts: () => [
      makeArtifact({
        id: 18196287684,
        name: 'phone-simulator',
        runId: 52639614738,
        branch: 'mc/issue-4',
        sha: 'bf5080355208aa0551c45471bc3225c1ef67028c',
      }),
    ],
    fetchRepoArtifacts: () => [],
  });
  assert.equal(skipped.found, 'false');
  assert.equal(skipped.run_id, '52639614738');
  assert.equal(skipped.head_branch, 'mc/issue-4');
  assert.equal(skipped.head_sha, 'bf50803');
  assert.match(skipped.skip_reason, /did not upload a non-expired LiftLog-ipa artifact/);

  const found = resolveIpaArtifact({
    repo: REPO,
    eventName: 'workflow_dispatch',
    inputRunId: '52641221833',
    fetchRunArtifacts: () => [
      makeArtifact({ id: 18195933883, name: 'LiftLog-ipa', runId: 52641221833 }),
    ],
    fetchRepoArtifacts: () => [],
  });
  assert.equal(found.found, 'true');
  assert.equal(found.artifact_id, '18195933883');
  assert.equal(found.phone_only_artifact_id, '');

  assert.throws(
    () =>
      resolveIpaArtifact({
        repo: REPO,
        eventName: 'workflow_dispatch',
        inputRunId: '../bad',
        fetchRunArtifacts: () => [],
        fetchRepoArtifacts: () => [],
      }),
    /Invalid run_id/,
  );
});

test('push and pull_request resolve matching SHA, then master, then latest, and fail if repo has none', () => {
  const masterArtifact = makeArtifact({
    id: 100,
    name: 'LiftLog-ipa',
    runId: 1000,
    branch: 'master',
    sha: 'aaaaaaa000000000000000000000000000000000',
  });
  const branchArtifact = makeArtifact({
    id: 200,
    name: 'LiftLog-ipa',
    runId: 2000,
    branch: 'mc/issue-7',
    sha: 'bbbbbbb000000000000000000000000000000000',
  });

  const bySha = resolveIpaArtifact({
    repo: REPO,
    eventName: 'pull_request',
    githubSha: 'bbbbbbb000000000000000000000000000000000',
    fetchRepoArtifacts: () => [masterArtifact, branchArtifact],
    fetchRunArtifacts: (runId) =>
      runId === '2000'
        ? [branchArtifact, makeArtifact({ id: 201, name: 'LiftLog-phone-only', runId: 2000 })]
        : [],
  });
  assert.equal(bySha.found, 'true');
  assert.equal(bySha.run_id, '2000');
  assert.equal(bySha.phone_only_artifact_id, '201');

  const byMaster = resolveIpaArtifact({
    repo: REPO,
    eventName: 'push',
    githubSha: 'ccccccc000000000000000000000000000000000',
    fetchRepoArtifacts: () => [branchArtifact, masterArtifact],
    fetchRunArtifacts: () => [masterArtifact],
  });
  assert.equal(byMaster.found, 'true');
  assert.equal(byMaster.run_id, '1000');

  assert.throws(
    () =>
      resolveIpaArtifact({
        repo: REPO,
        eventName: 'push',
        githubSha: 'ccccccc',
        fetchRepoArtifacts: () => [],
        fetchRunArtifacts: () => [],
      }),
    /No non-expired LiftLog-ipa artifact found in repository Actions history/,
  );
});

test('formatGithubOutputs collapses newlines into single-line key=value pairs', () => {
  const formatted = formatGithubOutputs({ found: 'false', skip_reason: 'line1\nline2\r\nline3' });
  assert.equal(formatted, 'found=false\nskip_reason=line1 line2 line3\n');
});
