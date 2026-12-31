// Resolves which LiftLog-ipa (and optional LiftLog-phone-only) artifact the Linux IPA Inspection workflow should inspect.
// For run-targeted triggers (workflow_run or workflow_dispatch with run_id), exits cleanly with found=false and a clear
// skip_reason when the run exists but did not upload a non-expired LiftLog-ipa artifact (e.g. macOS ipa job cancelled/failed).
// For repo-wide triggers (push, pull_request, blank workflow_dispatch), skips log-only LiftLog-ipa artifacts that do not
// contain LiftLog.ipa (e.g. from earlier cancelled/failed builds) so inspection resolves the newest packaged IPA.
import { execFileSync } from 'node:child_process';
import { appendFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { readZip } from './ipa-parsers.mjs';

const RUN_ID_RE = /^\d+$/;

function sanitizeOutputValue(value) {
  return String(value ?? '').replace(/[\r\n]+/g, ' ').trim();
}

export function formatGithubOutputs(result) {
  return Object.entries(result)
    .map(([k, v]) => `${k}=${sanitizeOutputValue(v)}`)
    .join('\n') + '\n';
}

function buildFoundOutput(repo, picked, phoneOnly) {
  const runId = String(picked.workflow_run.id);
  const headShaFull = picked.workflow_run.head_sha || '';
  return {
    found: 'true',
    run_id: runId,
    run_url: `https://github.com/${repo}/actions/runs/${runId}`,
    artifact_id: String(picked.id),
    artifact_name: picked.name,
    head_branch: picked.workflow_run.head_branch || '',
    head_sha_full: headShaFull,
    head_sha: headShaFull.slice(0, 7),
    created_at: picked.created_at || '',
    phone_only_artifact_id: phoneOnly ? String(phoneOnly.id) : '',
    skip_reason: '',
  };
}

function buildSkippedOutput(repo, targetRunId, { headBranch = '', headShaFull = '', reason }) {
  return {
    found: 'false',
    run_id: targetRunId,
    run_url: targetRunId ? `https://github.com/${repo}/actions/runs/${targetRunId}` : '',
    artifact_id: '',
    artifact_name: '',
    head_branch: headBranch,
    head_sha_full: headShaFull,
    head_sha: headShaFull.slice(0, 7),
    created_at: '',
    phone_only_artifact_id: '',
    skip_reason: reason,
  };
}

function resolveForRunId(targetRunId, { repo, fetchRunArtifacts, fallbackBranch = '', fallbackSha = '', conclusion = '' }) {
  if (!RUN_ID_RE.test(targetRunId)) {
    throw new Error(`Invalid run_id "${targetRunId}": expected a numeric workflow run ID`);
  }

  const runArtifacts = fetchRunArtifacts(targetRunId);
  const full = runArtifacts.find((a) => a.name === 'LiftLog-ipa' && !a.expired);
  if (full) {
    const phoneOnly = runArtifacts.find((a) => a.name === 'LiftLog-phone-only' && !a.expired);
    return buildFoundOutput(repo, full, phoneOnly);
  }

  const runMeta = runArtifacts.find((a) => a.workflow_run)?.workflow_run;
  const headBranch = runMeta?.head_branch || fallbackBranch || '';
  const headShaFull = runMeta?.head_sha || fallbackSha || '';
  const expiredFull = runArtifacts.find((a) => a.name === 'LiftLog-ipa' && a.expired);

  let reason;
  if (expiredFull) {
    reason = `iOS run ${targetRunId} LiftLog-ipa artifact has expired; skipping IPA inspection.`;
  } else {
    const details = [];
    if (conclusion) details.push(`conclusion: ${conclusion}`);
    const available = [...new Set(runArtifacts.filter((a) => !a.expired).map((a) => a.name))];
    details.push(available.length ? `available artifacts: ${available.join(', ')}` : 'no artifacts uploaded');
    reason = `iOS run ${targetRunId} did not upload a non-expired LiftLog-ipa artifact (${details.join('; ')}); skipping IPA inspection.`;
  }

  return buildSkippedOutput(repo, targetRunId, { headBranch, headShaFull, reason });
}

export function resolveIpaArtifact({
  repo,
  eventName = '',
  githubSha = '',
  inputRunId = '',
  workflowRunId = '',
  workflowRunBranch = '',
  workflowRunSha = '',
  workflowRunConclusion = '',
  fetchRunArtifacts,
  fetchRepoArtifacts,
  hasFullIpa = () => true,
}) {
  const targetInputRunId = String(inputRunId || '').trim();
  const targetWorkflowRunId = String(workflowRunId || '').trim();

  if (targetInputRunId) {
    return resolveForRunId(targetInputRunId, {
      repo,
      fetchRunArtifacts,
    });
  }

  if (eventName === 'workflow_run') {
    if (!targetWorkflowRunId) {
      return buildSkippedOutput(repo, '', {
        headBranch: workflowRunBranch,
        headShaFull: workflowRunSha,
        reason: 'workflow_run event did not provide a triggering iOS run ID; skipping IPA inspection.',
      });
    }
    return resolveForRunId(targetWorkflowRunId, {
      repo,
      fetchRunArtifacts,
      fallbackBranch: workflowRunBranch,
      fallbackSha: workflowRunSha,
      conclusion: workflowRunConclusion,
    });
  }

  const fullArtifacts = fetchRepoArtifacts('LiftLog-ipa').filter((a) => !a.expired);
  const seen = new Set();
  const candidates = [];
  for (const group of [
    fullArtifacts.filter((a) => githubSha && a.workflow_run?.head_sha === githubSha),
    fullArtifacts.filter((a) => a.workflow_run?.head_branch === 'master'),
    fullArtifacts,
  ]) {
    for (const artifact of group) {
      if (seen.has(artifact.id)) continue;
      seen.add(artifact.id);
      candidates.push(artifact);
    }
  }

  const picked = candidates.find((artifact) => hasFullIpa(artifact));
  if (!picked) {
    throw new Error('No non-expired LiftLog-ipa artifact containing LiftLog.ipa found in repository Actions history');
  }

  const runId = String(picked.workflow_run.id);
  const phoneOnly = fetchRunArtifacts(runId).find((a) => a.name === 'LiftLog-phone-only' && !a.expired);
  return buildFoundOutput(repo, picked, phoneOnly);
}

function ghApiJson(endpoint) {
  return JSON.parse(execFileSync('gh', ['api', endpoint], { encoding: 'utf8' }));
}

function artifactContainsFile(repo, artifact, fileName) {
  try {
    const zipBuf = execFileSync('gh', ['api', `repos/${repo}/actions/artifacts/${artifact.id}/zip`], {
      maxBuffer: 128 * 1024 * 1024,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    return readZip(zipBuf).entries.has(fileName);
  } catch (err) {
    const msg = sanitizeOutputValue(err?.message || err);
    console.error(`::warning::Skipping artifact ${artifact.id} (run ${artifact.workflow_run?.id ?? 'unknown'}): ${msg}`);
    return false;
  }
}

function runCli() {
  const repo = process.env.GITHUB_REPOSITORY;
  if (!repo) throw new Error('GITHUB_REPOSITORY is required');

  const result = resolveIpaArtifact({
    repo,
    eventName: process.env.EVENT_NAME || process.env.GITHUB_EVENT_NAME || '',
    githubSha: process.env.HEAD_SHA || process.env.GITHUB_SHA || '',
    inputRunId: process.env.INPUT_RUN_ID || '',
    workflowRunId: process.env.WORKFLOW_RUN_ID || '',
    workflowRunBranch: process.env.WORKFLOW_RUN_BRANCH || '',
    workflowRunSha: process.env.WORKFLOW_RUN_SHA || '',
    workflowRunConclusion: process.env.WORKFLOW_RUN_CONCLUSION || '',
    fetchRunArtifacts: (runId) => ghApiJson(`repos/${repo}/actions/runs/${runId}/artifacts?per_page=100`).artifacts || [],
    fetchRepoArtifacts: (name) =>
      ghApiJson(`repos/${repo}/actions/artifacts?name=${encodeURIComponent(name)}&per_page=100`).artifacts || [],
    hasFullIpa: (artifact) => artifactContainsFile(repo, artifact, 'LiftLog.ipa'),
  });

  const formatted = formatGithubOutputs(result);
  if (process.env.GITHUB_OUTPUT) {
    appendFileSync(process.env.GITHUB_OUTPUT, formatted);
  }
  process.stdout.write(formatted);

  if (result.found !== 'true') {
    console.log(`::notice::${sanitizeOutputValue(result.skip_reason)}`);
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  runCli();
}
