import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import test from 'node:test'

import {
  AUDIT_RULES,
  DEFAULT_MAX_ROUNDS,
  FOLLOW_UPS_BACKLOG_PATH,
  appendFollowUpsToBacklog,
  buildAuditBrief,
  validateAttestation,
  validateFollowUps,
} from '../.cauce/architecture-audit/workflow.mjs'

const REPO_ROOT = resolve(import.meta.dirname, '..')
const WORKFLOW_PATH = resolve(REPO_ROOT, '.cauce/architecture-audit/workflow.mjs')
const RECORD_FOLLOWUPS_SCRIPT = resolve(REPO_ROOT, 'tools/record-audit-followups.mjs')
const GUARDRAIL_SCRIPT = resolve(REPO_ROOT, 'apps/ios/scripts/check-ios-guardrails.py')
const CAUCE_CLI = resolve(homedir(), 'Work/cauce/cauce.mjs')

function makeTempRepo({ extraSwift = '', hazardSwift = '' } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'spiti-audit-test-'))
  execFileSync('git', ['init', '-b', 'master'], { cwd: dir, stdio: 'pipe' })
  execFileSync('git', ['config', 'user.email', 'test@example.com'], { cwd: dir, stdio: 'pipe' })
  execFileSync('git', ['config', 'user.name', 'Test'], { cwd: dir, stdio: 'pipe' })

  mkdirSync(join(dir, 'apps/ios/scripts'), { recursive: true })
  mkdirSync(join(dir, 'apps/ios/Spiti'), { recursive: true })
  writeFileSync(
    join(dir, 'apps/ios/scripts/check-ios-guardrails.py'),
    `#!/usr/bin/env python3
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location("real_guardrails", ${JSON.stringify(GUARDRAIL_SCRIPT)})
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
args = sys.argv[1:]
if "--structural-inventory" in args:
    raise SystemExit(mod.print_structural_inventory(pathlib.Path(args[-1]).resolve()))
if "--diff-hazards" in args:
    idx = args.index("--diff-hazards")
    raise SystemExit(mod.print_diff_hazards(pathlib.Path(args[-1]).resolve(), args[idx + 1]))
root = pathlib.Path(args[0]).resolve()
errs = mod.check_swift_files(root) + mod.check_no_animation_timelineview(root) + mod.check_workspace_store_published_ratchet(root)
if errs:
    for e in errs:
        print(e, file=sys.stderr)
    raise SystemExit(1)
print("ok")
`,
    'utf8',
  )
  writeFileSync(
    join(dir, 'apps/ios/Spiti/WorkspaceStore.swift'),
    'final class WorkspaceStore: ObservableObject {\n    private(set) var paths: [String] = []\n}\n',
    'utf8',
  )
  execFileSync('git', ['add', '.'], { cwd: dir, stdio: 'pipe' })
  execFileSync('git', ['commit', '-m', 'base'], { cwd: dir, stdio: 'pipe' })
  execFileSync('git', ['branch', 'base-ref'], { cwd: dir, stdio: 'pipe' })

  if (extraSwift) {
    writeFileSync(join(dir, 'apps/ios/Spiti/Feature.swift'), extraSwift, 'utf8')
  }
  if (hazardSwift) {
    writeFileSync(join(dir, 'apps/ios/Spiti/Hazard.swift'), hazardSwift, 'utf8')
  }
  if (extraSwift || hazardSwift) {
    execFileSync('git', ['add', '.'], { cwd: dir, stdio: 'pipe' })
    execFileSync('git', ['commit', '-m', 'candidate'], { cwd: dir, stdio: 'pipe' })
  }
  return dir
}

function runCauce(config, { key, dbPath }) {
  const res = spawnSync(
    process.execPath,
    ['--no-warnings', CAUCE_CLI, 'run', WORKFLOW_PATH, '--key', key, JSON.stringify(config), '--db', dbPath],
    { encoding: 'utf8' },
  )
  const status = spawnSync(
    process.execPath,
    ['--no-warnings', CAUCE_CLI, 'status', key, '--db', dbPath],
    { encoding: 'utf8' },
  )
  return {
    exitCode: res.status,
    stdout: res.stdout,
    stderr: res.stderr,
    status: status.status === 0 && status.stdout.trim() ? JSON.parse(status.stdout) : null,
  }
}

test('AUDIT_RULES includes Rule 9 and buildAuditBrief renders all 9 rules without hash theater', () => {
  assert.equal(AUDIT_RULES.length, 9)
  assert.match(AUDIT_RULES[8].name, /Inverted signals/i)
  const brief = buildAuditBrief({
    mode: 'review',
    target: { repo: '/tmp/r', base_ref: 'origin/master' },
    hazards: [{ file: 'Foo.swift', line: 10, kind: 'timer-or-poll-loop', snippet: 'Task.sleep' }],
    structuralInventory: 'Oversized Swift files: 0',
    depGraphMermaid: 'flowchart LR\n  A --> B',
  })
  assert.match(brief, /9\. \*\*Inverted signals/)
  assert.match(brief, /Runtime Signal Trace REQUIRED/)
  assert.match(brief, /Foo\.swift:10/)
  assert.match(brief, /```mermaid\nflowchart LR\n  A --> B\n```/)
  assert.doesNotMatch(brief, /CAUCE_WRITER/)

  const planBrief = buildAuditBrief({
    mode: 'plan',
    target: { repo: '/tmp/r', plan_path: 'specs/x/plan.md', spec_path: 'specs/x/spec.md' },
    round: 2,
    maxRounds: DEFAULT_MAX_ROUNDS,
    priorBlockers: ['Rule 7: WorkspaceStore monolith growth'],
  })
  assert.match(planBrief, /Plan-Mode Level of Abstraction/)
  assert.match(planBrief, /Audit Round Context \(Round 2 of 10\)/)
  assert.match(planBrief, /Rule 7: WorkspaceStore monolith growth/)
})

test('validateFollowUps and validateAttestation allow valid follow_ups on pass and reject malformed items', () => {
  const validFollowUp = {
    title: 'Shrink ViewEvaluator.swift',
    area: 'views',
    file: 'apps/ios/Spiti/ViewEvaluator.swift',
    whyReal: 'File is 1,861 lines and duplicates Android filter evaluation',
    whyOutOfScope: 'Unrelated to omnibar primitives',
  }
  assert.equal(validateFollowUps([validFollowUp]).ok, true)
  assert.equal(
    validateAttestation({
      verdict: 'pass',
      blockers: [],
      followUps: [validFollowUp],
      signalTrace: [],
      requiresSignalTrace: false,
    }).ok,
    true,
  )
  assert.equal(
    validateAttestation({
      verdict: 'pass',
      blockers: [],
      followUps: [{ title: 'Missing fields' }],
      signalTrace: [],
      requiresSignalTrace: false,
    }).ok,
    false,
  )
  assert.equal(
    validateAttestation({
      verdict: 'pass',
      blockers: [],
      followUps: [],
      signalTrace: [],
      requiresSignalTrace: true,
    }).ok,
    false,
  )
})

test('multi-round review audit stays under ONE run across needs_fixes -> passed and records follow-ups', () => {
  const repo = makeTempRepo({ extraSwift: 'struct CleanFeature { let value = 1 }\n' })
  const dbDir = mkdtempSync(join(tmpdir(), 'spiti-audit-db-'))
  const dbPath = join(dbDir, 'cauce.sqlite')
  const key = 'review:068-inline-blocks'
  try {
    const auditorScript = join(dbDir, 'auditor.mjs')
    writeFileSync(
      auditorScript,
      `import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
const round = Number(process.env.CAUCE_ROUND || '1')
const brief = readFileSync(process.env.CAUCE_AUDIT_BRIEF_FILE, 'utf8')
if (round === 1) {
  execFileSync(process.execPath, ['--no-warnings', process.env.CAUCE_CLI, 'set',
    'review.verdict=fail',
    'review.blockers=["Rule 6: duplicated helper"]',
    'review.follow_ups=[]',
    'review.signal_trace=[]',
  ], { stdio: 'inherit' })
} else {
  if (!brief.includes('Rule 6: duplicated helper')) {
    throw new Error('Round 2 brief missing prior round blocker!')
  }
  const followUps = JSON.stringify([{
    title: 'Extract shared helper',
    area: 'editor',
    file: 'apps/ios/Spiti/WorkspaceStore.swift',
    whyReal: 'Pre-existing duplication',
    whyOutOfScope: 'Untouched by feature 068',
  }])
  execFileSync(process.execPath, ['--no-warnings', process.env.CAUCE_CLI, 'set',
    'review.verdict=pass',
    'review.blockers=[]',
    'review.follow_ups=' + followUps,
    'review.signal_trace=[]',
  ], { stdio: 'inherit' })
}
`,
      'utf8',
    )

    const cfg = {
      mode: 'review',
      repo,
      baseRef: 'base-ref',
      auditorCmd: `${process.execPath} ${auditorScript}`,
    }

    // Round 1 fails and pauses in needs_fixes
    const r1 = runCauce(cfg, { key, dbPath })
    assert.equal(r1.exitCode, 0)
    assert.equal(r1.status.step, 'needs_fixes')
    assert.equal(r1.status.status, 'waiting')
    assert.equal(r1.status.round, 1)
    assert.equal(r1.status.runKey, key)
    assert.match(r1.status.title, /^review audit · /)
    assert.doesNotMatch(r1.status.title, /\([0-9a-f]{8}\)/)

    // Round 2 with the SAME --key continues the EXACT SAME runId and passes!
    const r2 = runCauce(cfg, { key, dbPath })
    assert.equal(r2.exitCode, 0)
    assert.equal(r2.status.runId, r1.status.runId)
    assert.equal(r2.status.round, 2)
    assert.equal(r2.status.step, 'passed')
    assert.equal(r2.status.status, 'completed')
    assert.equal(r2.status.conclusion, 'success')

    // Record follow-ups using the run key + dbPath
    const rec = execFileSync(process.execPath, [RECORD_FOLLOWUPS_SCRIPT, key, repo, dbPath], { encoding: 'utf8' })
    const parsedRec = JSON.parse(rec)
    assert.equal(parsedRec.added, 1)
    assert.ok(existsSync(join(repo, FOLLOW_UPS_BACKLOG_PATH)))
  } finally {
    rmSync(repo, { recursive: true, force: true })
    rmSync(dbDir, { recursive: true, force: true })
  }
})

test('round cap escalates cleanly on maxRounds failure', () => {
  const repo = makeTempRepo({ extraSwift: 'struct CleanFeature { let value = 1 }\n' })
  const dbDir = mkdtempSync(join(tmpdir(), 'spiti-audit-cap-'))
  const dbPath = join(dbDir, 'cauce.sqlite')
  const key = 'review:cap-test'
  try {
    const auditorCmd = `${process.execPath} -e 'require("node:child_process").execFileSync(process.execPath, ["--no-warnings", process.env.CAUCE_CLI, "set", "review.verdict=fail", "review.blockers=[\\"Rule 3: legacy shim\\"]", "review.follow_ups=[]", "review.signal_trace=[]"])'`
    const cfg = { mode: 'review', repo, baseRef: 'base-ref', maxRounds: 2, auditorCmd }

    const r1 = runCauce(cfg, { key, dbPath })
    assert.equal(r1.status.step, 'needs_fixes')
    assert.equal(r1.status.round, 1)

    const r2 = runCauce(cfg, { key, dbPath })
    assert.equal(r2.exitCode, 1)
    assert.equal(r2.status.runId, r1.status.runId)
    assert.equal(r2.status.round, 2)
    assert.equal(r2.status.step, 'escalated')
    assert.equal(r2.status.status, 'completed')
    assert.equal(r2.status.conclusion, 'failure')
  } finally {
    rmSync(repo, { recursive: true, force: true })
    rmSync(dbDir, { recursive: true, force: true })
  }
})

test('appendFollowUpsToBacklog writes and deduplicates follow-ups', () => {
  const dir = mkdtempSync(join(tmpdir(), 'spiti-followups-'))
  try {
    const items = [{
      title: 'Shrink ViewEvaluator.swift',
      area: 'views',
      file: 'apps/ios/Spiti/ViewEvaluator.swift',
      whyReal: '1861 lines',
      whyOutOfScope: 'Unrelated',
    }]
    const first = appendFollowUpsToBacklog(dir, { mode: 'plan', targetLabel: 'specs/068/plan.md', followUps: items })
    assert.equal(first.added, 1)
    const second = appendFollowUpsToBacklog(dir, { mode: 'plan', targetLabel: 'specs/068/plan.md', followUps: items })
    assert.equal(second.added, 0)
    assert.equal(second.skipped, 1)
    const text = readFileSync(join(dir, FOLLOW_UPS_BACKLOG_PATH), 'utf8')
    assert.match(text, /### Shrink ViewEvaluator\.swift/)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
