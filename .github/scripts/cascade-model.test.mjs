// Run with npm ci --ignore-scripts && node --test .github/scripts/cascade-model.test.mjs.
// Check the workflow expressions themselves. GitHub scheduling, locks and the
// effects of a job on the cluster are outside this finite model.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { data, Evaluator, Lexer, Parser } from '@actions/expressions';
import { load } from 'js-yaml';

const workflow = name => load(readFileSync(new URL(`../workflows/${name}.yml`, import.meta.url), 'utf8'));
const { jobs } = workflow('server-production-deployment');
const results = ['success', 'failure', 'cancelled', 'skipped'];
const flags = ['false', 'true'];

function expression(source) {
  const always = { name: 'always', minArgs: 0, maxArgs: 0, call: () => new data.BooleanData(true) };
  const { tokens } = new Lexer(source.trim().replace(/^\$\{\{|\}\}$/g, '')).lex();
  const tree = new Parser(tokens, ['steps', 'needs', 'jobs', 'inputs'], [always]).parse();
  return context => new Evaluator(tree, JSON.parse(JSON.stringify(context), data.reviver),
    new Map([['always', always]])).evaluate().coerceString();
}

function* combinations([key, ...keys], values, state = {}) {
  if (!key) return yield state;
  for (const value of values) yield* combinations(keys, values, { ...state, [key]: value });
}

test('the processor release does not import compiled artifacts from GHCR', () => {
  const action = load(readFileSync(new URL('../actions/xcresult-processor-release/action.yml', import.meta.url), 'utf8'));
  const commands = action.runs.steps.flatMap(step => step.run?.match(/\boras\s+\S+/g) ?? []);
  assert.deepEqual(commands, ['oras login', 'oras push']);
});

test('every deploy leg pins the processor tarball built by this run', () => {
  const needs = {
    'xcresult-processor-release-key': { outputs: { reuse_digest: 'previous' } },
    'build-xcresult-processor-release': { outputs: { tarball_digest: 'current' } },
  };
  for (const name of ['canary', 'production', 'production-hotfix']) {
    assert.equal(expression(jobs[name].with.xcresult_processor_release_digest)({ needs }), 'current', name);
  }
});

test('prebuilt images require a processor layer digest; source builds supply their own', () => {
  const { guard_production_source: guard, deploy } = workflow('server-deployment').jobs;
  const check = guard.steps.find(step => step.id === 'processor-digest');
  const digest = `sha256:${'ab'.repeat(32)}`;
  const tag = 'sha-0123456789ab';
  for (const [image_tag, xcresult_processor_release_digest, status] of [
    [tag, '', 1], [tag, digest.slice(0, -1), 1], [tag, `${digest}\nextra`, 1],
    [tag, digest.replace('sha256:', 'sha512:'), 1], ['', 'invalid', 1],
    [tag, digest, 0], ['', digest, 0], ['', '', 0],
  ]) {
    const inputs = { image_tag, xcresult_processor_release_digest };
    const env = Object.fromEntries(Object.entries(check.env).map(([key, value]) => [key, expression(value)({ inputs })]));
    const result = spawnSync('bash', ['-e', '-c', check.run], { env });
    assert.equal(result.status, status, JSON.stringify(inputs));
    if (status === 0) {
      const needs = { 'build-xcresult-processor-release': { outputs: { tarball_digest: 'built' } } };
      assert.equal(expression(deploy.env.XCRESULT_PROCESSOR_RELEASE_DIGEST)({ inputs, needs }),
        xcresult_processor_release_digest || 'built');
    }
  }
});

test('all image builds agree on every combination of change and release signals', () => {
  const required = expression(jobs['check-releases'].outputs['build-required']);
  const builds = ['build', 'build-images', 'build-sandbox-template', 'build-sandboxd', 'build-xcresult-processor-release'];
  const gates = builds.map(name => expression(jobs[name].if));
  const releases = ['runners-controller', 'stable-egress-controller', 'egress-tree-agent', 'capi-scaleway', 'xcresult-processor-image'];
  for (const state of combinations(['paths', 'kura', ...releases], flags)) {
    const outputs = Object.fromEntries(releases.map(name => [`${name}-should-release`, state[name]]));
    const decision = required({ steps: { check: { outputs }, deployable: { outputs: { 'deployable-changed': state.paths } },
      kura: { outputs: { 'kura-changed': state.kura } } } });
    const needs = { 'check-releases': { result: 'success', outputs: { 'build-required': decision } } };
    for (const gate of gates) assert.equal(gate({ needs }), String(Object.values(state).includes('true')), JSON.stringify(state));
  }
});

test('only a complete release may queue for canary or take the hotfix route, never both', () => {
  const queue = expression(jobs['canary-queue'].if);
  const bypass = expression(jobs['production-hotfix'].if);
  const builds = ['build', 'build-images', 'build-sandbox-template', 'build-sandboxd', 'build-xcresult-processor-release'];
  for (const state of combinations([...builds, 'xcresult-processor-mirror'], results)) {
    for (const { infra, tagged, hotfix } of combinations(['infra', 'tagged', 'hotfix'], flags)) {
      const needs = Object.fromEntries(Object.entries(state).map(([name, result]) => [name, { result }]));
      needs.release = { outputs: { 'infra-tagged': tagged } };
      needs['check-releases'] = { outputs: { 'infra-should-release': infra, 'is-hotfix': hotfix } };
      const ready = (infra !== 'true' || tagged === 'true') && builds.every(name => state[name] === 'success') &&
        !['failure', 'cancelled'].includes(state['xcresult-processor-mirror']);
      assert.deepEqual([queue({ needs }), bypass({ needs })],
        [String(ready && hotfix === 'false'), String(ready && hotfix === 'true')], JSON.stringify(needs));
    }
  }
});

test('a queue decision is valid only if the guard finished successfully', () => {
  const canary = expression(jobs.canary.if);
  const needs = Object.fromEntries(jobs.canary.needs.map(name => [name, { result: 'success' }]));
  for (const result of results) for (const proceed of flags) {
    needs['canary-queue'] = { result, outputs: { proceed } };
    assert.equal(canary({ needs }), String(result === 'success' && proceed === 'true'), `proceed=${proceed} → ${result}`);
  }
});

test('production requires a successful canary that actually deployed, unless explicitly routed to hotfix', () => {
  const promote = expression(jobs.production.if);
  const stage = expression(workflow('server-canary-stage').on.workflow_call.outputs.deployed.value);
  const needs = Object.fromEntries(jobs.production.needs.map(name => [name, { result: 'success' }]));
  for (const result of results) for (const { infra, tagged, hotfix, deployed } of combinations(['infra', 'tagged', 'hotfix', 'deployed'], flags)) {
    needs.release.outputs = { 'infra-tagged': tagged };
    needs['check-releases'].outputs = { 'infra-should-release': infra, 'is-hotfix': hotfix };
    needs.canary = { result, outputs: { deployed: stage({ jobs: { canary: { outputs: { deployed } } } }) } };
    const infraReady = infra !== 'true' || tagged === 'true';
    assert.equal(promote({ needs }), String(infraReady && result === 'success' && deployed === 'true' && hotfix === 'false'), JSON.stringify(needs));
  }
});

test('permission to deploy, actual deployment and post-deploy probes are distinct transitions', () => {
  const deploy = workflow('server-deployment');
  const upgrade = expression(deploy.jobs.deploy.outputs.deployed);
  const deployed = expression(deploy.on.workflow_call.outputs.deployed.value);
  const probe = expression(jobs['simulators-probe'].if);
  for (const result of results) {
    const outputs = result === 'skipped' ? {} : { deployed: upgrade({ steps: { 'deploy-chart': { outcome: result } } }) };
    const actual = deployed({ jobs: { guard_production_source: { outputs: { proceed: 'true' } }, deploy: { outputs } } });
    assert.equal(actual, String(result === 'success'), `allowed → ${result}`);
  }
  const stage = expression(workflow('server-production-stage').on.workflow_call.outputs.deployed.value);
  for (const leg of jobs['simulators-probe'].needs) {
    for (const result of results) for (const deployed of flags) {
      const value = stage({ jobs: { production: { outputs: { deployed } } } });
      const needs = { production: { result: 'skipped' }, 'production-hotfix': { result: 'skipped' } };
      needs[leg] = { result, outputs: { deployed: value } };
      assert.equal(probe({ needs }), String(result === 'success' && deployed === 'true'), JSON.stringify(needs));
    }
  }
});
