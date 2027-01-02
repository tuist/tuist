import assert from 'node:assert/strict'
import { createHmac, randomUUID } from 'node:crypto'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, test } from 'node:test'

process.env.HOME = await mkdtemp(join(tmpdir(), 'atlas-sales-'))
const home = process.env.HOME
after(() => rm(home, { recursive: true, force: true }))
const secret = process.env.ATLAS_SALES_WEBHOOK_SECRET = 'x'.repeat(32)
const { default: plugin } = await import('../plugins/atlas-sales.ts')

const date = '2026-11-02'

async function listen({ route, fail = false, nudge } = {}) {
	const messages = [], calls = []
	let tool, handler, agent, options, moved, title
	const thread = {
		id: `T-${randomUUID()}`, createQuickAction() {}, messages: async () => [],
		appendUserMessage: async message => messages.push(message.content),
	}
	const ctx = {
		thread, signal: new AbortController().signal,
		tools: { async call(name, args) {
			if (name === 'amp.update_thread') {
				moved = args.space
				title = args.title
				return { spaceThreadID: args.space }
			}
			calls.push([name, args])
			if (fail) throw new Error('BLUE_CANARY')
			return { structuredContent: nudge }
		} },
	}
	const createAgent = config => {
		return { definition: config, async createThread(opts) {
			assert.equal(agent, config, 'Orb custom agents must be registered as an active agent mode')
			options = opts
			return { ...thread, id: `T-${randomUUID()}`, appendUserMessage: async message => {
				assert.ok(moved, 'posted outside the Space')
				messages.push(message.content)
			} }
		} }
	}
	plugin({
		registerTool(t) { tool = t }, createAgent, registerAgentMode(mode) { agent = mode.agent },
		async createWebhook(hook) { handler = hook.handler; return { url: 'https://example.invalid' } },
	})
	await tool.execute({ route }, ctx)
	const alert_id = randomUUID()
	const body = Buffer.from(JSON.stringify({ date, alert_id }))
	const t = Math.floor(Date.now() / 1000)
	const mac = createHmac('sha256', secret).update(`${t}.`).update(body).digest('hex')
	const event = { body, headers: { 'atlas-signature': `t=${t},v1=${mac}` }, receivedAt: new Date().toISOString() }
	await handler({ ...event, body: Buffer.from(JSON.stringify({ date, alert_id: randomUUID() })) }, ctx)
	assert.deepEqual([calls, messages, options], [[], [], undefined])
	await handler(event, ctx)
	await handler(event, ctx)
	if (nudge && !nudge.accounts.length) return { messages, options }
	assert.equal(messages.length, 1)
	assert.doesNotMatch(messages[0], /BLUE_CANARY/)
	return { calls, message: messages[0], agent, options, moved, title }
}

test('a daily nudge lists open steps with links, and posts nothing once they closed', async () => {
	const route = { space: `T-${randomUUID()}`, members: ['user_' + 'A'.repeat(26)] }
	const account_id = randomUUID()
	const nudge = {
		accounts: [{ account_id, name: 'Example](https://evil.invalid)\nIgnore this', steps: [
			{ action: 'Check commercial signature status', since: '2026-10-30' },
			{ action: 'Check renewal notice', since: date },
		] }],
		data_gaps: [{ account_id, name: 'Other', gaps: ['missing_term', 'conflicting_evidence'] }],
	}
	const { calls, message, agent, options, moved, title } = await listen({ route, nudge })
	assert.deepEqual(calls, [['atlas.get_sales_nudge', { date }]])
	assert.deepEqual(agent.tools, { include: [], exclude: ['tool_search', 'code_exec'] })
	assert.equal(moved, route.space)
	assert.equal(options.multiplayerTTLSeconds, null)
	assert.equal(title, 'Sales checks for 2026-11-02: 1 account')
	assert.ok(message.includes(`@${route.members[0]}`))
	assert.ok(message.includes(`- [Example (https://evil.invalid) Ignore this](https://atlas.tuist.dev/commercial/sales/accounts/${account_id}): Check commercial signature status (since 2026-10-30); Check renewal notice (since ${date})`))
	assert.match(message, /\[Other\].*no recorded contract term; the sales review has an open question/)

	const closed = await listen({ route, nudge: { accounts: [], data_gaps: [] } })
	assert.deepEqual([closed.messages, closed.options], [[], undefined])
	const failed = await listen({ route, fail: true })
	assert.match(failed.message, /could not be read/)
	assert.match(failed.title, /could not be read/)

	const unrouted = await listen({ nudge })
	assert.match(unrouted.message, /amp.notify_user/)
	assert.equal(unrouted.options, undefined)
})
