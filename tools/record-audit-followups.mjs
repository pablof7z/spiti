#!/usr/bin/env node
import { execFileSync } from 'node:child_process'
import { homedir } from 'node:os'
import { resolve } from 'node:path'

import { appendFollowUpsToBacklog } from '../.cauce/architecture-audit/workflow.mjs'

const [runRef, repoArg, dbArg] = process.argv.slice(2)
if (!runRef) {
  console.error('Usage: node tools/record-audit-followups.mjs <run-id-or-key> [repo-path] [db-path]')
  process.exit(1)
}

const cauceCli = resolve(homedir(), 'Work/cauce/cauce.mjs')
const statusArgs = ['--no-warnings', cauceCli, 'status', runRef, ...(dbArg ? ['--db', resolve(dbArg)] : [])]
const raw = execFileSync(process.execPath, statusArgs, { encoding: 'utf8' })
const status = JSON.parse(raw)
const attrs = status.attributes ?? {}
const followUps = attrs.review?.follow_ups ?? []
const repo = resolve(repoArg ?? attrs.target?.repo ?? process.cwd())
const mode = attrs.target?.mode ?? 'review'
const targetLabel =
  mode === 'plan'
    ? attrs.target?.plan_path ?? 'plan'
    : `${attrs.target?.base_ref ?? 'origin/master'}...HEAD`

const result = appendFollowUpsToBacklog(repo, {
  mode,
  targetLabel,
  followUps,
})

console.log(JSON.stringify(result))
