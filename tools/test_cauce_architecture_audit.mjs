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
  computeTargetRevision,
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
    'final class WorkspaceStore: ObservableObject {\n    @Published private(set) var paths: [String] = []\n}\n',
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

function runCauce(config, dbPath) {
  const res = spawnSync(
    process.execPath,
    ['--no-warnings', CAUCE_CLI, 'run', WORKFLOW_PATH, JSON.stringify(config), '--db', dbPath],
    { encoding: 'utf8' },
  )
  const status = spawnSync(
    process.execPath,
    ['--no-warnings', CAUCE_CLI, 'status', dbPath],
    { encoding: 'utf8' },
  )
  return {
    exitCode: res.status,
    stdout: res.stdout,
    stderr: res.stderr,
    status: status.status === 0 && status.stdout.trim() ? JSON.parse(status.stdout) : null,
  }
}

test('AUDIT_RULES includes Rule 9 and buildAuditBrief renders all 9 rules', () => {
  assert.equal(AUDIT_RULES.length, 9)
  assert.match(AUDIT_RULES[8].name, /Inverted signals/i)
  const brief = buildAuditBrief({
    mode: 'review',
    target: { repo: '/tmp/r', base_ref: 'origin/master', revision: 'abcdef1234567890' },
    hazards: [{ file: 'Foo.swift', line: 10, kind: 'timer-or-poll-loop', snippet: 'Task.sleep' }],
    structuralInventory: 'Oversized Swift files: 0',
    depGraphMermaid: 'flowchart LR\n  A --> B',
  })
  assert.match(brief, /9\. \*\*Inverted signals/)
  assert.match(brief, /Runtime Signal Trace REQUIRED/)
  assert.match(brief, /Foo\.swift:10/)
  assert.match(brief, /```mermaid\nflowchart LR\n  A --> B\n```/)
  assert.match(brief, /Causal-Delta Scope Rule/)
  assert.match(brief, /Evidence-or-Drop Rule/)
  assert.match(brief, /Review-Mode Concrete Diff Bar/)
  assert.match(brief, /review\.follow_ups/)

  const planBrief = buildAuditBrief({
    mode: 'plan',
    target: { repo: '/tmp/r', plan_path: 'specs/x/plan.md', spec_path: 'specs/x/spec.md', revision: 'abcdef1234567890' },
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
      followUps: 'not-an-array',
      signalTrace: [],
      requiresSignalTrace: false,
    }).ok,
    false,
  )
})

test('appendFollowUpsToBacklog writes markdown and deduplicates repeat runs idempotently', () => {
  const dir = mkdtempSync(join(tmpdir(), 'spiti-followups-test-'))
  try {
    const items = [
      {
        title: 'Extract ViewEvaluator filter engine',
        area: 'views',
        file: 'apps/ios/Spiti/ViewEvaluator.swift',
        whyReal: '1,861-line file exceeds ceiling',
        whyOutOfScope: 'Outside feature 067 scope',
      },
    ]
    const first = appendFollowUpsToBacklog(dir, {
      mode: 'plan',
      targetLabel: 'specs/067/plan.md',
      revision: '1234567890abcdef',
      followUps: items,
      date: '2026-12-28',
    })
    assert.equal(first.added, 1)
    assert.equal(first.skipped, 0)
    const content = readFileSync(join(dir, FOLLOW_UPS_BACKLOG_PATH), 'utf8')
    assert.match(content, /### Extract ViewEvaluator filter engine/)
    assert.match(content, /apps\/ios\/Spiti\/ViewEvaluator\.swift/)

    const second = appendFollowUpsToBacklog(dir, {
      mode: 'plan',
      targetLabel: 'specs/067/plan.md',
      revision: '1234567890abcdef',
      followUps: items,
      date: '2026-12-28',
    })
    assert.equal(second.added, 0)
    assert.equal(second.skipped, 1)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('validateAttestation enforces strict blockers array and Runtime Signal Trace', () => {
  assert.equal(
    validateAttestation({ verdict: 'pass', blockers: [], signalTrace: [], requiresSignalTrace: false }).ok,
    true,
  )
  // Non-array blockers (e.g. string) must be rejected even on pass
  assert.equal(
    validateAttestation({
      verdict: 'pass',
      blockers: 'Rule 1: bypass',
      signalTrace: [],
      requiresSignalTrace: false,
    }).ok,
    false,
  )
  // Non-string array element must be rejected
  assert.equal(
    validateAttestation({
      verdict: 'pass',
      blockers: [{ rule: 1 }],
      signalTrace: [],
      requiresSignalTrace: false,
    }).ok,
    false,
  )
  assert.equal(
    validateAttestation({
      verdict: 'pass',
      blockers: [],
      signalTrace: [],
      requiresSignalTrace: true,
    }).ok,
    false,
  )
  assert.equal(
    validateAttestation({
      verdict: 'pass',
      blockers: [],
      signalTrace: [
        {
          surface: 'Foo.swift:10',
          trigger: 'push event',
          workPerWakeup: 'O(1) map update',
          blastRadiusAndCancellation: 'single leaf view; cancelled on disappear',
        },
      ],
      requiresSignalTrace: true,
    }).ok,
    true,
  )
})

test('computeTargetRevision handles untracked nested git repos and separates plan repos', () => {
  const repoA = makeTempRepo({ extraSwift: 'struct A {}\n' })
  const repoB = makeTempRepo({ extraSwift: 'struct A {}\n' })
  try {
    // Untracked nested git repo must not crash with EISDIR
    const nested = join(repoA, 'scratch-subrepo')
    mkdirSync(nested)
    execFileSync('git', ['init', '-b', 'master'], { cwd: nested, stdio: 'pipe' })
    const revReview = computeTargetRevision({ mode: 'review', repo: repoA, baseRef: 'base-ref' })
    assert.equal(revReview.length, 64)

    // Identical plan.md + spec.md across different repos must produce distinct revisions
    writeFileSync(join(repoA, 'plan.md'), '# Plan\n', 'utf8')
    writeFileSync(join(repoA, 'spec.md'), '# Spec\n', 'utf8')
    writeFileSync(join(repoB, 'plan.md'), '# Plan\n', 'utf8')
    writeFileSync(join(repoB, 'spec.md'), '# Spec\n', 'utf8')
    const revPlanA = computeTargetRevision({ mode: 'plan', repo: repoA, planPath: 'plan.md', specPath: 'spec.md' })
    const revPlanB = computeTargetRevision({ mode: 'plan', repo: repoB, planPath: 'plan.md', specPath: 'spec.md' })
    assert.notEqual(revPlanA, revPlanB)
  } finally {
    rmSync(repoA, { recursive: true, force: true })
    rmSync(repoB, { recursive: true, force: true })
  }
})

test('Cauce admission controller end-to-end: clean pass, staged hazard block, staged tamper block, string blockers block, full trace pass, guardrail fail-fast', {
  skip: !existsSync(CAUCE_CLI),
}, () => {
  const workTmp = mkdtempSync(join(tmpdir(), 'spiti-cauce-dbs-'))
  try {
    // 1. Clean diff + valid pass -> reaches `passed`
    const cleanRepo = makeTempRepo({ extraSwift: 'struct CleanFeature { let x = 1 }\n' })
    const r1 = runCauce(
      {
        mode: 'review',
        repo: cleanRepo,
        baseRef: 'base-ref',
        auditorCmd: `"$CAUCE_NODE" --no-warnings "$CAUCE_CLI" set review.verdict=pass 'review.blockers=[]' 'review.signal_trace=[]'`,
      },
      join(workTmp, 'clean.db'),
    )
    assert.equal(r1.exitCode, 0, r1.stderr)
    assert.equal(r1.status.step, 'passed')

    // 2. Post-preflight STAGED tamper (`git add`) must be blocked by live revision freshness
    const rTamperStaged = runCauce(
      {
        mode: 'review',
        repo: cleanRepo,
        baseRef: 'base-ref',
        auditorCmd: `echo "func sneaky() async { while true { try? await Task.sleep(for: .seconds(1)) } }" >> apps/ios/Spiti/Feature.swift && git add apps/ios/Spiti/Feature.swift && "$CAUCE_NODE" --no-warnings "$CAUCE_CLI" set review.verdict=pass 'review.blockers=[]' 'review.signal_trace=[]'`,
      },
      join(workTmp, 'tamper-staged.db'),
    )
    assert.equal(rTamperStaged.exitCode, 2)
    assert.equal(rTamperStaged.status.step, 'audit')

    // 3. Staged-only hazard (already staged before run) triggers requiresSignalTrace and blocks bare pass
    const rStagedHazard = runCauce(
      {
        mode: 'review',
        repo: cleanRepo,
        baseRef: 'base-ref',
        auditorCmd: `"$CAUCE_NODE" --no-warnings "$CAUCE_CLI" set review.verdict=pass 'review.blockers=[]' 'review.signal_trace=[]'`,
      },
      join(workTmp, 'staged-hazard.db'),
    )
    assert.equal(rStagedHazard.exitCode, 2)
    assert.equal(rStagedHazard.status.step, 'audit')
    assert.equal(rStagedHazard.status.attributes.checks.hazards.requiresSignalTrace, true)

    // 4. Same staged hazard + complete 3-line signal_trace -> reaches `passed`
    const traceJson = JSON.stringify([
      {
        surface: 'Feature.swift:2',
        trigger: '1Hz loop',
        workPerWakeup: 'O(1) check',
        blastRadiusAndCancellation: 'none',
      },
    ])
    const rStagedPass = runCauce(
      {
        mode: 'review',
        repo: cleanRepo,
        baseRef: 'base-ref',
        auditorCmd: `"$CAUCE_NODE" --no-warnings "$CAUCE_CLI" set review.verdict=pass 'review.blockers=[]' 'review.signal_trace=${traceJson}'`,
      },
      join(workTmp, 'staged-pass.db'),
    )
    assert.equal(rStagedPass.exitCode, 0, rStagedPass.stderr)
    assert.equal(rStagedPass.status.step, 'passed')
    rmSync(cleanRepo, { recursive: true, force: true })

    // 5. Deterministic guardrail failure (TimelineView(.animation)) fails fast in preflight without running auditor_cmd
    const badGuardrailRepo = makeTempRepo({
      extraSwift: 'import SwiftUI\nstruct Bad { var body: some View { TimelineView(.animation(minimumInterval: 1.0/60.0)) { _ in EmptyView() } } }\n',
    })
    const markerFile = join(workTmp, 'auditor-should-not-run')
    const r5 = runCauce(
      {
        mode: 'review',
        repo: badGuardrailRepo,
        baseRef: 'base-ref',
        auditorCmd: `touch "${markerFile}" && "$CAUCE_NODE" --no-warnings "$CAUCE_CLI" set review.verdict=pass 'review.blockers=[]' 'review.signal_trace=[]'`,
      },
      join(workTmp, 'guardrail-fail.db'),
    )
    assert.equal(r5.status.step, 'failed')
    assert.equal(existsSync(markerFile), false, 'Auditor must not run when preflight guardrails fail')
    rmSync(badGuardrailRepo, { recursive: true, force: true })

    // 6. Pass with non-empty review.follow_ups succeeds and record-audit-followups.mjs writes backlog file
    const followUpRepo = makeTempRepo({ extraSwift: 'struct CleanWithFollowUp { let x = 1 }\n' })
    const followUpsJson = JSON.stringify([
      {
        title: 'Pre-existing sync cleanup',
        area: 'sync',
        file: 'crates/notes-peer/src/checkpoint.rs',
        whyReal: 'Full snapshot rewrites on large rooms',
        whyOutOfScope: 'Outside CleanWithFollowUp scope',
      },
    ])
    const followUpDb = join(workTmp, 'followup-pass.db')
    const r6 = runCauce(
      {
        mode: 'review',
        repo: followUpRepo,
        baseRef: 'base-ref',
        auditorCmd: `"$CAUCE_NODE" --no-warnings "$CAUCE_CLI" set review.verdict=pass 'review.blockers=[]' 'review.follow_ups=${followUpsJson}' 'review.signal_trace=[]'`,
      },
      followUpDb,
    )
    assert.equal(r6.exitCode, 0, r6.stderr)
    assert.equal(r6.status.step, 'passed')
    const recOut = execFileSync(process.execPath, [RECORD_FOLLOWUPS_SCRIPT, followUpDb, followUpRepo], {
      encoding: 'utf8',
    })
    assert.equal(JSON.parse(recOut).added, 1)
    assert.match(
      readFileSync(join(followUpRepo, FOLLOW_UPS_BACKLOG_PATH), 'utf8'),
      /### Pre-existing sync cleanup/,
    )

    // 7. Round cap exceeded (round 11 > maxRounds 10) fails fast in preflight without invoking auditor
    const capMarker = join(workTmp, 'auditor-cap-should-not-run')
    const r7 = runCauce(
      {
        mode: 'review',
        repo: followUpRepo,
        baseRef: 'base-ref',
        round: 11,
        maxRounds: 10,
        auditorCmd: `touch "${capMarker}" && "$CAUCE_NODE" --no-warnings "$CAUCE_CLI" set review.verdict=pass 'review.blockers=[]' 'review.signal_trace=[]'`,
      },
      join(workTmp, 'round-cap.db'),
    )
    assert.equal(r7.status.step, 'failed')
    assert.equal(r7.status.attributes.checks.roundCap.ok, false)
    assert.equal(existsSync(capMarker), false, 'Auditor must not run when round cap is exceeded')
    rmSync(followUpRepo, { recursive: true, force: true })
  } finally {
    rmSync(workTmp, { recursive: true, force: true })
  }
})
