import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, dirname, join, resolve } from 'node:path'

/**
 * Multi-round Cauce workflow for Spiti+ architecture audits.
 *
 * Usage:
 *   cauce run .cauce/architecture-audit/workflow.mjs --key plan:<feature-slug> '<config-json-or-path>'
 *   cauce run .cauce/architecture-audit/workflow.mjs --key review:<branch-or-slug> '<config-json-or-path>'
 *
 * Re-running with the same --key after fixing blockers continues the SAME run as round 2, 3, ...
 * until it reaches `passed` (or `escalated` at maxRounds).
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

function targetLabelFor({ mode, repo, planPath, key }) {
  if (mode === 'plan' && planPath) {
    const parent = basename(dirname(planPath))
    return parent && parent !== '.' ? parent : basename(planPath)
  }
  try {
    const branch = runGit(repo, ['rev-parse', '--abbrev-ref', 'HEAD']).trim()
    if (branch && branch !== 'HEAD' && branch !== 'master' && branch !== 'main') return branch
  } catch {}
  return key || basename(repo)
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

  const followUpsCheck = validateFollowUps(followUps)
  if (!followUpsCheck.ok) {
    return { ok: false, reason: followUpsCheck.reason }
  }

  if (verdict === 'fail') {
    if (blockers.length === 0) {
      return { ok: false, reason: 'review.verdict="fail" requires at least one non-empty blocker in review.blockers' }
    }
    return { ok: true }
  }

  if (blockers.length > 0) {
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
      : `Audit target: git diff ${target.base_ref}...HEAD + working tree (repo=${target.repo})`

  const abstractionRule =
    mode === 'plan'
      ? '3. **Plan-Mode Level of Abstraction:** You are auditing a *plan*, not a final code diff. Audit structural architecture: ownership boundaries, legacy deletion, monolith growth, parallel registries, opaque boundary crossings, and coarse signal/polling architecture. Do NOT fail a plan for omitting exhaustive wire-level recovery tables, quota math, or line-by-line error handling that belong in implementation/code review.'
      : '3. **Review-Mode Concrete Diff Bar:** You are auditing a concrete code diff. Ground every blocker in actual diff lines (and called handlers when tracing FFI/IPC wakeup work). Do NOT block on unrelated pre-existing code outside the diff.'

  const priorRoundBlock =
    round > 1 && Array.isArray(priorBlockers) && priorBlockers.length > 0
      ? [
          `## Audit Round Context (Round ${round} of ${maxRounds})`,
          'Focus on verifying that prior blockers were resolved without introducing new in-scope architectural defects. Do NOT re-litigate settled design choices or widen scope into new subsystems.',
          'Prior round blockers to verify:',
          ...priorBlockers.map(b => `- ${b}`),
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
    'Submit your attestation in ONE `cauce set` command:',
    '  - On PASS: `cauce set review.verdict=pass review.blockers=\'[]\' review.follow_ups=\'[...]\' review.signal_trace=\'[...]\'`',
    '  - On FAIL: `cauce set review.verdict=fail review.blockers=\'["Rule N: ..."]\' review.follow_ups=\'[...]\' review.signal_trace=\'[...]\'`',
  ]
    .filter(line => line !== null && line !== undefined)
    .join('\n')
}

export function appendFollowUpsToBacklog(repo, { mode, targetLabel, followUps, date = new Date().toISOString().slice(0, 10) }) {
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
    const titlePresent = normalizedExisting.includes(`### ${item.title.trim().toLowerCase()}`)
    const filePresent = normalizedExisting.includes(`\`${item.file.trim().toLowerCase()}\``)
    if (titlePresent && filePresent) {
      skipped += 1
      continue
    }
    newBlocks.push(
      [
        `### ${item.title.trim()}`,
        `- **Area:** ${item.area.trim()} | **File:** \`${item.file.trim()}\` | **Captured:** ${date} (${mode}, \`${targetLabel}\`)`,
        `- **Why real:** ${item.whyReal.trim()}`,
        `- **Why out of scope:** ${item.whyOutOfScope.trim()}`,
        '',
      ].join('\n'),
    )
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
    throw new Error('Config must provide a non-empty auditorCmd')
  }
  if (mode === 'plan' && !planPath) {
    throw new Error('mode="plan" requires planPath')
  }
  const maxRounds = Number(cfg.maxRounds ?? cfg.max_rounds ?? DEFAULT_MAX_ROUNDS)
  if (!Number.isInteger(maxRounds) || maxRounds < 1) {
    throw new Error(`Invalid maxRounds "${cfg.maxRounds}"; expected a positive integer`)
  }
  return { mode, repo, baseRef, planPath, specPath, auditorCmd: auditorCmd.trim(), maxRounds }
}

function writeBriefFile(attrs, ctx) {
  mkdirSync(ctx.runDir, { recursive: true })
  const briefPath = join(ctx.runDir, `brief-round-${ctx.round}.md`)
  const content = buildAuditBrief({
    mode: attrs.target.mode,
    target: attrs.target,
    hazards: attrs.checks?.hazards?.hazards ?? [],
    structuralInventory: attrs.checks?.guardrails?.structuralInventory ?? '',
    depGraphMermaid: attrs.checks?.depGraph?.mermaid ?? '',
    round: ctx.round,
    maxRounds: attrs.target.max_rounds ?? DEFAULT_MAX_ROUNDS,
    priorBlockers: attrs.review?.prior_blockers ?? [],
  })
  writeFileSync(briefPath, content, 'utf8')
  return briefPath
}

export default {
  name: 'architecture-audit',
  initial: 'preflight',
  init: ([rawArg], ctx) => {
    const cfg = parseInitConfig(rawArg)
    return {
      'target.mode': cfg.mode,
      'target.repo': cfg.repo,
      'target.base_ref': cfg.baseRef,
      'target.plan_path': cfg.planPath,
      'target.spec_path': cfg.specPath,
      'target.auditor_cmd': cfg.auditorCmd,
      'target.max_rounds': cfg.maxRounds,
      'target.label': targetLabelFor({ mode: cfg.mode, repo: cfg.repo, planPath: cfg.planPath, key: ctx.key }),
    }
  },
  onContinue: (attrs, [rawArg], ctx) => {
    const patch = {}
    if (Array.isArray(attrs.review?.blockers) && attrs.review.blockers.length > 0) {
      patch['review.prior_blockers'] = attrs.review.blockers
    }
    if (rawArg) {
      const cfg = parseInitConfig(rawArg)
      patch['target.mode'] = cfg.mode
      patch['target.repo'] = cfg.repo
      patch['target.base_ref'] = cfg.baseRef
      patch['target.plan_path'] = cfg.planPath
      patch['target.spec_path'] = cfg.specPath
      patch['target.auditor_cmd'] = cfg.auditorCmd
      patch['target.max_rounds'] = cfg.maxRounds
      patch['target.label'] = targetLabelFor({ mode: cfg.mode, repo: cfg.repo, planPath: cfg.planPath, key: ctx.key })
    }
    return patch
  },
  attributes: {
    'target.mode': {},
    'target.repo': {},
    'target.base_ref': {},
    'target.plan_path': {},
    'target.spec_path': {},
    'target.auditor_cmd': {},
    'target.max_rounds': {},
    'target.label': {},
    'checks.guardrails': {
      inputs: ['target.mode', 'target.repo'],
      volatile: true,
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
      inputs: ['target.mode', 'target.repo', 'target.base_ref'],
      volatile: true,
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
      inputs: ['target.mode', 'target.repo', 'target.base_ref'],
      volatile: true,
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
        } catch {
          return { ok: true, mermaid: '' }
        }
      },
    },
    'review.verdict': {},
    'review.blockers': { initial: [] },
    'review.prior_blockers': { initial: [] },
    'review.follow_ups': { initial: [] },
    'review.signal_trace': { initial: [] },
  },
  display: ({ attrs, step, round, key }) => {
    const order = ['preflight', 'audit', 'passed']
    const mode = attrs.target?.mode ?? 'review'
    const label = attrs.target?.label ?? key ?? 'audit'
    return {
      title: `${mode} audit · ${label}`,
      stage: step,
      summary: round > 1 ? `round ${round}` : `${mode} audit`,
      progress: { current: Math.max(0, order.indexOf(step)), total: order.length - 1, label: 'phases' },
    }
  },
  steps: {
    preflight: {
      description: 'Run deterministic static guardrails, structural inventory, and diff hazard scan.',
      transitions: [
        {
          id: 'round-cap-exceeded',
          to: 'escalated',
          when: (a, ctx) => ctx.round > (a.target?.max_rounds ?? DEFAULT_MAX_ROUNDS),
        },
        {
          id: 'preflight-failed',
          to: 'needs_fixes',
          when: a =>
            a.checks?.guardrails?.ok === false ||
            a.checks?.hazards?.ok === false,
        },
        {
          id: 'preflight-passed',
          to: 'audit',
          when: a =>
            a.checks?.guardrails?.ok === true &&
            a.checks?.hazards?.ok === true,
        },
      ],
    },
    audit: {
      description: 'Run zero-context hostile architecture auditor.',
      reset: ['review.verdict', 'review.blockers', 'review.follow_ups', 'review.signal_trace'],
      commands: [
        {
          name: 'hostile-auditor',
          command: a => a.target.auditor_cmd,
          cwd: a => a.target.repo,
          env: (a, ctx) => ({
            CAUCE_AUDIT_MODE: a.target.mode,
            CAUCE_AUDIT_BRIEF_FILE: writeBriefFile(a, ctx),
            CAUCE_REQUIRES_SIGNAL_TRACE: String(Boolean(a.checks?.hazards?.requiresSignalTrace)),
          }),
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
          id: 'rejected-cap',
          to: 'escalated',
          when: (a, ctx) => {
            if (a.review?.verdict !== 'fail') return false
            if (ctx.round < (a.target?.max_rounds ?? DEFAULT_MAX_ROUNDS)) return false
            return validateAttestation({
              verdict: a.review?.verdict,
              blockers: a.review?.blockers,
              followUps: a.review?.follow_ups,
              signalTrace: a.review?.signal_trace,
              requiresSignalTrace: false,
            }).ok
          },
        },
        {
          id: 'rejected',
          to: 'needs_fixes',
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
    needs_fixes: {
      description: 'Waiting for fixes. Re-run with the same --key to start the next audit round.',
      wait: true,
      continueTo: 'preflight',
    },
    passed: { terminal: true, conclusion: 'success' },
    escalated: { terminal: true, conclusion: 'failure' },
  },
}
