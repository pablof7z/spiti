import { createHash, randomBytes } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

/**
 * Self-contained Cauce v2 admission-control workflow for Spiti+ architecture audits.
 *
 * Single source of truth for the 9-rule hostile architecture & runtime-signal rubric,
 * deterministic preflight gates (guardrails + structural inventory + diff hazard scan),
 * live revision freshness checks, and structured Runtime Signal Trace attestation.
 *
 * Usage:
 *   ~/Work/cauce/cauce.mjs run .cauce/architecture-audit/workflow.mjs '<config-json-or-path>'
 */

export const DEFAULT_MAX_ROUNDS = 10
export const FOLLOW_UPS_BACKLOG_PATH = 'docs/architecture-follow-ups.md'

export const AUDIT_RULES = Object.freeze([
  Object.freeze({
    id: 1,
    name: 'Hardcoded exceptions / special-case lists',
    detail:
      'Branching on literal names or paths (e.g., README.md, "views", "lock", special-case directory prefixes, or consumer-side forks for note vs. view vs. virtual path) outside the single boundary layer that owns that mapping.',
  }),
  Object.freeze({
    id: 2,
    name: 'SRP / layer & opaque-boundary leaks',
    detail:
      'Exposing internal IDs/UUIDs in user or agent interfaces, callers inspecting/trimming/synthesizing a boundary\'s internal string/path format instead of passing opaque boundary values, dumping filesystem/history metadata into user content/frontmatter, routing binary blobs through text/CRDT layers, or spawning duplicate processes instead of IPC.',
  }),
  Object.freeze({
    id: 3,
    name: 'Dual paths / legacy shims',
    detail:
      'Keeping an old mechanism alongside a new one, preserving compatibility layers with no external callers, or bolting a workaround onto an obsolete model instead of fixing the owning boundary.',
  }),
  Object.freeze({
    id: 4,
    name: 'Wrong owner',
    detail:
      'Placing a neighboring system\'s policy inside this repo/layer (e.g., Mosaico orchestration lifecycle inside Spiti+, UI rules inside storage, storage rules inside UI).',
  }),
  Object.freeze({
    id: 5,
    name: 'YAGNI from examples',
    detail:
      'Building viewers, caps, or extra machinery for illustrative examples rather than the stated requirement.',
  }),
  Object.freeze({
    id: 6,
    name: 'Duplicated mechanism / missed shared primitive',
    detail:
      'Copying a pattern, fix, or helper from another file/feature instead of extracting a shared primitive underneath both callers.',
  }),
  Object.freeze({
    id: 7,
    name: 'Monolith dumping / mixed-responsibility files',
    detail:
      'Growing an already-oversized file (>1,000 non-comment code lines in --structural-inventory) or bundling unrelated owners in one file instead of extracting cohesive single-owner files.',
  }),
  Object.freeze({
    id: 8,
    name: 'Hand-synced parallel registries',
    detail:
      'Adding or extending a hand-maintained list/table/switch that mirrors another ID enum or catalog instead of projecting from one single-source-of-truth catalog.',
  }),
  Object.freeze({
    id: 9,
    name: 'Inverted signals, unbounded wakeup work, or coarse invalidation blast radius',
    detail:
      '(a) Polling/high-Hz timers where push/signaling or low-Hz cadence belongs, (b) waking on unrelated events to full-scan/re-read disk/re-run crypto/re-spawn subprocesses instead of maintaining incremental state, (c) @Published root-store ticks broadcasting per-item or transient updates globally, or (d) uncancelled blocking loops/FFI waits that pile up on lifecycle churn. When tracing Work per wakeup across an FFI/IPC call, inspect the called handler.',
  }),
])

function runGit(repo, args) {
  return execFileSync('git', ['-C', repo, ...args], {
    encoding: 'utf8',
    maxBuffer: 32 * 1024 * 1024,
  })
}

export function computeTargetRevision({ mode, repo, baseRef, planPath, specPath }) {
  const hash = createHash('sha256')
  hash.update(`mode:${mode}\nrepo:${resolve(repo)}\n`)

  if (mode === 'plan') {
    for (const [label, path] of [
      ['plan', planPath],
      ['spec', specPath],
    ]) {
      hash.update(`file:${label}:${path ?? ''}\n`)
      if (path) {
        const full = resolve(repo, path)
        if (!existsSync(full)) {
          throw new Error(`Missing ${label} file: ${full}`)
        }
        hash.update(readFileSync(full))
        hash.update('\n')
      }
    }
    return hash.digest('hex')
  }

  const base = baseRef || 'origin/master'
  const head = runGit(repo, ['rev-parse', 'HEAD']).trim()
  const mergeBase = runGit(repo, ['merge-base', base, 'HEAD']).trim()
  const liveDiff = runGit(repo, ['diff', '--no-color', mergeBase])
  const cachedDiff = runGit(repo, ['diff', '--cached', '--no-color'])
  const untracked = runGit(repo, ['ls-files', '--others', '--exclude-standard'])
    .split('\n')
    .map(line => line.trim())
    .filter(Boolean)
    .sort()

  hash.update(`base:${base}\nmergeBase:${mergeBase}\nhead:${head}\n`)
  hash.update('---live---\n')
  hash.update(liveDiff)
  hash.update('\n---cached---\n')
  hash.update(cachedDiff)
  hash.update('\n---untracked---\n')
  for (const rel of untracked) {
    const full = resolve(repo, rel)
    if (!existsSync(full) || !statSync(full).isFile()) continue
    hash.update(`untracked:${rel}\n`)
    hash.update(readFileSync(full))
    hash.update('\n')
  }
  return hash.digest('hex')
}

export function validateFollowUps(followUps) {
  if (followUps === undefined || followUps === null) {
    return { ok: true, items: [] }
  }
  if (!Array.isArray(followUps)) {
    return { ok: false, reason: 'review.follow_ups must be an array of objects' }
  }
  const requiredFields = ['title', 'area', 'file', 'whyReal', 'whyOutOfScope']
  for (let i = 0; i < followUps.length; i += 1) {
    const item = followUps[i]
    if (!item || typeof item !== 'object' || Array.isArray(item)) {
      return { ok: false, reason: `review.follow_ups[${i}] must be an object` }
    }
    const missing = requiredFields.filter(
      field => typeof item[field] !== 'string' || item[field].trim().length === 0,
    )
    if (missing.length > 0) {
      return {
        ok: false,
        reason: `review.follow_ups[${i}] missing non-empty field(s): ${missing.join(', ')}`,
      }
    }
  }
  return { ok: true, items: followUps }
}

export function validateAttestation({ verdict, blockers, followUps, signalTrace, requiresSignalTrace }) {
  if (verdict !== 'pass' && verdict !== 'fail') {
    return { ok: false, reason: 'review.verdict must be "pass" or "fail"' }
  }

  if (!Array.isArray(blockers)) {
    return { ok: false, reason: 'review.blockers must be an array of strings' }
  }
  for (let i = 0; i < blockers.length; i += 1) {
    if (typeof blockers[i] !== 'string' || blockers[i].trim().length === 0) {
      return { ok: false, reason: `review.blockers[${i}] must be a non-empty string` }
    }
  }
  const blockerList = blockers

  const followUpsCheck = validateFollowUps(followUps)
  if (!followUpsCheck.ok) {
    return { ok: false, reason: followUpsCheck.reason }
  }

  if (verdict === 'fail') {
    if (blockerList.length === 0) {
      return { ok: false, reason: 'review.verdict="fail" requires at least one non-empty blocker in review.blockers' }
    }
    return { ok: true }
  }

  if (blockerList.length > 0) {
    return { ok: false, reason: 'review.verdict="pass" cannot include non-empty review.blockers' }
  }

  if (requiresSignalTrace) {
    const entries = Array.isArray(signalTrace)
      ? signalTrace
      : signalTrace && typeof signalTrace === 'object'
        ? [signalTrace]
        : []
    if (entries.length === 0) {
      return {
        ok: false,
        reason: 'Diff touches reactive/async surfaces: review.signal_trace is required before passing',
      }
    }
    for (let i = 0; i < entries.length; i += 1) {
      const entry = entries[i]
      const missingFields = ['trigger', 'workPerWakeup', 'blastRadiusAndCancellation'].filter(
        field => typeof entry?.[field] !== 'string' || entry[field].trim().length === 0,
      )
      if (missingFields.length > 0) {
        return {
          ok: false,
          reason: `review.signal_trace[${i}] missing non-empty field(s): ${missingFields.join(', ')}`,
        }
      }
    }
  }

  return { ok: true }
}

export function buildAuditBrief({
  mode,
  target,
  hazards = [],
  structuralInventory = '',
  depGraphMermaid = '',
  round = 1,
  maxRounds = DEFAULT_MAX_ROUNDS,
  priorBlockers = [],
}) {
  const rulesBlock = AUDIT_RULES.map(r => `${r.id}. **${r.name}:** ${r.detail}`).join('\n')
  const hazardBlock =
    mode === 'plan'
      ? 'Plan mode: static diff hazard scan does not apply (set `review.signal_trace=[]`).'
      : hazards.length > 0
        ? [
            'Detected reactive/async/invalidation hazard surfaces in this diff (Runtime Signal Trace REQUIRED):',
            ...hazards.slice(0, 30).map(h => `- ${h.file}:${h.line} [${h.kind}] ${h.snippet}`),
            '',
            'You MUST submit a structured `review.signal_trace` JSON array with `{ "surface", "trigger", "workPerWakeup", "blastRadiusAndCancellation" }` covering each hazard surface. When tracing `workPerWakeup` across an FFI/IPC call, read the called handler in the repo.',
          ].join('\n')
        : 'No static diff hazard triggers detected (set `review.signal_trace=[]` if none apply).'

  const targetBlock =
    mode === 'plan'
      ? `Audit target: plan=${target.plan_path} spec=${target.spec_path ?? '(none)'} (repo=${target.repo})`
      : `Audit target: git diff ${target.base_ref}...HEAD + working tree (repo=${target.repo}, revision=${target.revision.slice(0, 12)})`

  const abstractionRule =
    mode === 'plan'
      ? '3. **Plan-Mode Level of Abstraction:** You are auditing a *plan*, not a final code diff. Audit structural architecture: ownership boundaries, legacy deletion, monolith growth, parallel registries, opaque boundary crossings, and coarse signal/polling architecture. Do NOT fail a plan for omitting exhaustive wire-level recovery tables, quota math, or line-by-line error handling that belong in implementation/code review.'
      : '3. **Review-Mode Concrete Diff Bar:** You are auditing a concrete code diff. Ground every blocker in actual diff lines (and called handlers when tracing FFI/IPC wakeup work). Do NOT block on unrelated pre-existing code outside the diff.'

  const priorRoundBlock =
    round > 1
      ? [
          `## Audit Round Context (Round ${round} of ${maxRounds})`,
          'Focus on verifying that prior blockers were resolved without introducing new in-scope architectural defects. Do NOT re-litigate settled design choices or widen scope into new subsystems.',
          ...(Array.isArray(priorBlockers) && priorBlockers.length > 0
            ? ['Prior round blockers to verify:', ...priorBlockers.map(b => `- ${b}`)]
            : []),
        ].join('\n')
      : ''

  return [
    `You are a zero-context principal software engineer running a high-signal Spiti+ ${mode} architecture audit.`,
    'Your job is to catch real in-scope architectural defects — not to invent speculative corner cases or expand scope into unrelated subsystems.',
    'Ignore formatting, wording, and style nits.',
    '',
    targetBlock,
    '',
    '## Scope & Evidence Rules (STRICT)',
    '1. **Causal-Delta Scope Rule:** Only fail (`review.blockers`) on architectural defects *introduced or worsened by this change* within the spec\'s stated scope. If you notice a real pre-existing bug or tech debt in untouched code or an adjacent subsystem, record it in `review.follow_ups` — NEVER in `review.blockers`.',
    '2. **Evidence-or-Drop Rule:** Every blocker must cite (a) the Rule number, (b) the concrete in-scope file/symbol/plan section, and (c) the realistic architectural defect or failure mode. Do NOT block on speculative multi-failure cascades or hypothetical edge cases.',
    abstractionRule,
    priorRoundBlock ? `\n${priorRoundBlock}` : '',
    '',
    'Fail if this change introduces or worsens ANY of these 9 architectural defects within scope:',
    rulesBlock,
    '',
    hazardBlock,
    '',
    structuralInventory ? `Structural inventory:\n${structuralInventory}` : '',
    depGraphMermaid
      ? `Cross-boundary effect/dependency subgraph for this diff (tools/dep_graph.py):\n\`\`\`mermaid\n${depGraphMermaid}\n\`\`\``
      : '',
    '',
    'Out-of-scope findings (`review.follow_ups`) are allowed on BOTH `pass` and `fail`. Each entry MUST be `{ "title", "area", "file", "whyReal", "whyOutOfScope" }` (all non-empty strings). Use `review.follow_ups=[]` if none.',
    '',
    'Submit your attestation atomically in ONE `cauce set` command using your `CAUCE_WRITER` capability:',
    '  - On PASS: `cauce set review.verdict=pass review.blockers=\'[]\' review.follow_ups=\'[...]\' review.signal_trace=\'[...]\'`',
    '  - On FAIL: `cauce set review.verdict=fail review.blockers=\'["Rule N: ..."]\' review.follow_ups=\'[...]\' review.signal_trace=\'[...]\'`',
  ]
    .filter(line => line !== null && line !== undefined)
    .join('\n')
}

export function appendFollowUpsToBacklog(repo, { mode, targetLabel, revision, followUps, date = new Date().toISOString().slice(0, 10) }) {
  const check = validateFollowUps(followUps)
  if (!check.ok) {
    throw new Error(check.reason)
  }
  const backlogPath = resolve(repo, FOLLOW_UPS_BACKLOG_PATH)
  if (check.items.length === 0) {
    return { backlogPath, added: 0, skipped: 0 }
  }

  let existing = ''
  if (existsSync(backlogPath)) {
    existing = readFileSync(backlogPath, 'utf8')
  } else {
    mkdirSync(resolve(repo, 'docs'), { recursive: true })
    existing = [
      '# Architecture Audit Follow-Ups',
      '',
      'Real pre-existing bugs and adjacent-subsystem architectural debt surfaced during Spiti+ architecture audits without broadening the audited feature\'s scope.',
      '',
    ].join('\n')
  }

  const normalizedExisting = existing.toLowerCase()
  const newBlocks = []
  let skipped = 0
  for (const item of check.items) {
    const dedupeKey = `${item.title.trim().toLowerCase()}|${item.file.trim().toLowerCase()}`
    const titlePresent = normalizedExisting.includes(`### ${item.title.trim().toLowerCase()}`)
    const filePresent = normalizedExisting.includes(`\`${item.file.trim().toLowerCase()}\``)
    if (titlePresent && filePresent) {
      skipped += 1
      continue
    }
    newBlocks.push(
      [
        `### ${item.title.trim()}`,
        `- **Area:** ${item.area.trim()} | **File:** \`${item.file.trim()}\` | **Captured:** ${date} (${mode}, \`${targetLabel}\`, rev \`${(revision ?? '').slice(0, 12)}\`)`,
        `- **Why real:** ${item.whyReal.trim()}`,
        `- **Why out of scope:** ${item.whyOutOfScope.trim()}`,
        '',
      ].join('\n'),
    )
    void dedupeKey
  }

  if (newBlocks.length > 0) {
    const sep = existing.endsWith('\n\n') ? '' : existing.endsWith('\n') ? '\n' : '\n\n'
    writeFileSync(backlogPath, `${existing}${sep}${newBlocks.join('\n')}`, 'utf8')
  }
  return { backlogPath, added: newBlocks.length, skipped }
}

function parseInitConfig(rawArg) {
  if (!rawArg) {
    throw new Error('Pass a JSON string or path to a JSON config file as the first argument')
  }
  const text = rawArg.trim().startsWith('{') ? rawArg : readFileSync(resolve(rawArg), 'utf8')
  const cfg = JSON.parse(text)
  const mode = cfg.mode ?? 'review'
  if (mode !== 'review' && mode !== 'plan') {
    throw new Error(`Invalid mode "${mode}"; expected "review" or "plan"`)
  }
  const repo = resolve(cfg.repo ?? process.cwd())
  const baseRef = cfg.baseRef ?? cfg.base_ref ?? 'origin/master'
  const planPath = cfg.planPath ?? cfg.plan_path ?? null
  const specPath = cfg.specPath ?? cfg.spec_path ?? null
  const auditorCmd = cfg.auditorCmd ?? cfg.auditor_cmd ?? ''
  if (!auditorCmd || typeof auditorCmd !== 'string' || auditorCmd.trim().length === 0) {
    throw new Error('Config must provide a non-empty auditorCmd (no unauthenticated bypass allowed)')
  }
  if (mode === 'plan' && !planPath) {
    throw new Error('mode="plan" requires planPath')
  }
  const roundRaw = cfg.round ?? 1
  const maxRoundsRaw = cfg.maxRounds ?? cfg.max_rounds ?? DEFAULT_MAX_ROUNDS
  const round = Number(roundRaw)
  const maxRounds = Number(maxRoundsRaw)
  if (!Number.isInteger(round) || round < 1) {
    throw new Error(`Invalid round "${roundRaw}"; expected a positive integer`)
  }
  if (!Number.isInteger(maxRounds) || maxRounds < 1) {
    throw new Error(`Invalid maxRounds "${maxRoundsRaw}"; expected a positive integer`)
  }
  const priorBlockers = Array.isArray(cfg.priorBlockers ?? cfg.prior_blockers)
    ? (cfg.priorBlockers ?? cfg.prior_blockers).filter(b => typeof b === 'string' && b.trim().length > 0)
    : []
  return { mode, repo, baseRef, planPath, specPath, auditorCmd: auditorCmd.trim(), round, maxRounds, priorBlockers }
}

function checkLiveRevision(attrs) {
  try {
    const live = computeTargetRevision({
      mode: attrs.target.mode,
      repo: attrs.target.repo,
      baseRef: attrs.target.base_ref,
      planPath: attrs.target.plan_path,
      specPath: attrs.target.spec_path,
    })
    if (live !== attrs.target.revision) {
      return {
        ok: false,
        reason: `Target changed on disk after preflight (expected ${attrs.target.revision.slice(0, 12)}, live ${live.slice(0, 12)})`,
      }
    }
    return { ok: true }
  } catch (err) {
    return { ok: false, reason: `Revision check failed: ${err.message}` }
  }
}

function writeBriefFile(attrs) {
  const dir = join(tmpdir(), 'spiti-cauce-audit-briefs')
  mkdirSync(dir, { recursive: true })
  const nonce = randomBytes(6).toString('hex')
  const briefPath = join(dir, `brief-${attrs.target.revision.slice(0, 12)}-${nonce}.md`)
  const content = buildAuditBrief({
    mode: attrs.target.mode,
    target: attrs.target,
    hazards: attrs.checks?.hazards?.hazards ?? [],
    structuralInventory: attrs.checks?.guardrails?.structuralInventory ?? '',
    depGraphMermaid: attrs.checks?.depGraph?.mermaid ?? '',
    round: attrs.target.round ?? 1,
    maxRounds: attrs.target.max_rounds ?? DEFAULT_MAX_ROUNDS,
    priorBlockers: attrs.target.prior_blockers ?? [],
  })
  writeFileSync(briefPath, content, 'utf8')
  return briefPath
}

export default {
  name: 'architecture-audit',
  initial: 'preflight',
  init: ([rawArg]) => {
    const cfg = parseInitConfig(rawArg)
    const revision = computeTargetRevision(cfg)
    return {
      'target.mode': cfg.mode,
      'target.repo': cfg.repo,
      'target.base_ref': cfg.baseRef,
      'target.plan_path': cfg.planPath,
      'target.spec_path': cfg.specPath,
      'target.auditor_cmd': cfg.auditorCmd,
      'target.revision': revision,
      'target.round': cfg.round,
      'target.max_rounds': cfg.maxRounds,
      'target.prior_blockers': cfg.priorBlockers,
    }
  },
  attributes: {
    'target.mode': {},
    'target.repo': {},
    'target.base_ref': {},
    'target.plan_path': {},
    'target.spec_path': {},
    'target.auditor_cmd': {},
    'target.revision': {},
    'target.round': {},
    'target.max_rounds': {},
    'target.prior_blockers': {},
    'checks.roundCap': {
      inputs: ['target.round', 'target.max_rounds'],
      compute(a) {
        const round = a.target.round ?? 1
        const maxRounds = a.target.max_rounds ?? DEFAULT_MAX_ROUNDS
        if (round > maxRounds) {
          return {
            ok: false,
            reason: `Audit round ${round} exceeds max_rounds (${maxRounds}); stop looping and escalate to the user.`,
          }
        }
        return { ok: true, round, maxRounds }
      },
    },
    'checks.guardrails': {
      inputs: ['target.mode', 'target.repo', 'target.revision'],
      compute(a) {
        const script = resolve(a.target.repo, 'apps/ios/scripts/check-ios-guardrails.py')
        if (!existsSync(script)) {
          return { ok: false, reason: `Missing guardrail script: ${script}`, structuralInventory: '' }
        }
        let structuralInventory = ''
        try {
          structuralInventory = execFileSync('python3', [script, '--structural-inventory', a.target.repo], {
            encoding: 'utf8',
            maxBuffer: 8 * 1024 * 1024,
          }).trim()
        } catch (err) {
          return {
            ok: false,
            reason: `Structural inventory failed: ${(err.stderr?.toString() || err.message).trim().slice(-240)}`,
            structuralInventory: '',
          }
        }
        if (a.target.mode === 'plan') {
          return { ok: true, structuralInventory }
        }
        try {
          execFileSync('python3', [script, a.target.repo], {
            encoding: 'utf8',
            stdio: 'pipe',
            maxBuffer: 8 * 1024 * 1024,
          })
          return { ok: true, structuralInventory }
        } catch (err) {
          return {
            ok: false,
            reason: (err.stderr?.toString() || err.stdout?.toString() || err.message).trim().slice(-400),
            structuralInventory,
          }
        }
      },
    },
    'checks.hazards': {
      inputs: ['target.mode', 'target.repo', 'target.base_ref', 'target.revision'],
      compute(a) {
        if (a.target.mode === 'plan') {
          return { ok: true, requiresSignalTrace: false, hazards: [] }
        }
        const script = resolve(a.target.repo, 'apps/ios/scripts/check-ios-guardrails.py')
        try {
          const out = execFileSync(
            'python3',
            [script, '--diff-hazards', a.target.base_ref || 'origin/master', a.target.repo],
            { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 },
          )
          const parsed = JSON.parse(out)
          return {
            ok: true,
            requiresSignalTrace: Boolean(parsed.requiresSignalTrace),
            hazards: Array.isArray(parsed.hazards) ? parsed.hazards : [],
          }
        } catch (err) {
          return {
            ok: false,
            requiresSignalTrace: true,
            hazards: [],
            reason: `Diff hazard scan failed: ${(err.stderr?.toString() || err.message).trim().slice(-240)}`,
          }
        }
      },
    },
    'checks.depGraph': {
      inputs: ['target.mode', 'target.repo', 'target.base_ref', 'target.revision'],
      compute(a) {
        if (a.target.mode === 'plan') {
          return { ok: true, mermaid: '' }
        }
        const script = resolve(a.target.repo, 'tools/dep_graph.py')
        if (!existsSync(script)) {
          return { ok: true, mermaid: '' }
        }
        try {
          const base = a.target.base_ref || 'origin/master'
          const mergeBase = runGit(a.target.repo, ['merge-base', base, 'HEAD']).trim()
          const out = execFileSync(
            'python3',
            [script, '--repo', a.target.repo, 'mermaid', '--diff', mergeBase, '--depth', '3', '--max-nodes', '35'],
            { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], maxBuffer: 8 * 1024 * 1024 },
          )
          return { ok: true, mermaid: out.trim() }
        } catch (err) {
          // Exit 2 means the diff touched no Swift/Rust symbols (e.g. docs/JS-only diff); treat as empty advisory graph.
          if (err && typeof err.status === 'number' && err.status === 2) {
            return { ok: true, mermaid: '' }
          }
          return { ok: true, mermaid: '' }
        }
      },
    },
    'review.verdict': { scope: ['target.revision'] },
    'review.blockers': { scope: ['target.revision'] },
    'review.follow_ups': { scope: ['target.revision'] },
    'review.signal_trace': { scope: ['target.revision'] },
  },
  display: ({ attrs, step }) => {
    const order = ['preflight', 'audit', 'passed']
    return {
      stage: step,
      summary: `${attrs.target?.mode ?? 'review'} audit (${(attrs.target?.revision ?? '').slice(0, 8)})`,
      progress: { current: Math.max(0, order.indexOf(step)), total: order.length - 1, label: 'phases' },
    }
  },
  steps: {
    preflight: {
      description: 'Run deterministic static guardrails, structural inventory, and diff hazard scan.',
      transitions: [
        {
          id: 'preflight-failed',
          to: 'failed',
          when: a =>
            a.checks?.roundCap?.ok === false ||
            a.checks?.guardrails?.ok === false ||
            a.checks?.hazards?.ok === false,
        },
        {
          id: 'preflight-passed',
          to: 'audit',
          when: a =>
            a.checks?.roundCap?.ok === true &&
            a.checks?.guardrails?.ok === true &&
            a.checks?.hazards?.ok === true,
        },
      ],
    },
    audit: {
      description: 'Run zero-context hostile architecture auditor with strict CAUCE_WRITER capability.',
      reset: ['review.*'],
      commands: [
        {
          name: 'hostile-auditor',
          command: a => a.target.auditor_cmd,
          cwd: a => a.target.repo,
          env: a => ({
            CAUCE_AUDIT_MODE: a.target.mode,
            CAUCE_AUDIT_BRIEF_FILE: writeBriefFile(a),
            CAUCE_TARGET_REVISION: a.target.revision,
            CAUCE_REQUIRES_SIGNAL_TRACE: String(Boolean(a.checks?.hazards?.requiresSignalTrace)),
          }),
          allowed: ['review.*'],
        },
      ],
      transitions: [
        {
          id: 'approved',
          to: 'passed',
          when: a => {
            if (!a.checks?.guardrails?.ok) {
              return { ok: false, reason: a.checks?.guardrails?.reason ?? 'Guardrails failed', missing: ['checks.guardrails'] }
            }
            const freshness = checkLiveRevision(a)
            if (!freshness.ok) {
              return { ok: false, reason: freshness.reason, missing: ['target.revision'] }
            }
            const att = validateAttestation({
              verdict: a.review?.verdict,
              blockers: a.review?.blockers,
              followUps: a.review?.follow_ups,
              signalTrace: a.review?.signal_trace,
              requiresSignalTrace: Boolean(a.checks?.hazards?.requiresSignalTrace),
            })
            if (!att.ok) {
              return { ok: false, reason: att.reason, missing: ['review.verdict', 'review.follow_ups', 'review.signal_trace'] }
            }
            return a.review?.verdict === 'pass'
              ? true
              : { ok: false, reason: 'Verdict is not pass', missing: ['review.verdict'] }
          },
        },
        {
          id: 'rejected',
          to: 'failed',
          when: a => {
            if (a.review?.verdict !== 'fail') return false
            const att = validateAttestation({
              verdict: a.review?.verdict,
              blockers: a.review?.blockers,
              followUps: a.review?.follow_ups,
              signalTrace: a.review?.signal_trace,
              requiresSignalTrace: false,
            })
            return att.ok ? true : { ok: false, reason: att.reason, missing: ['review.blockers', 'review.follow_ups'] }
          },
        },
      ],
    },
    passed: { terminal: true },
    failed: { terminal: true },
  },
}
