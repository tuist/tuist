// Run with npm ci --ignore-scripts && node --test .github/scripts/cascade-model.test.mjs.
// Check the workflow expressions themselves. GitHub scheduling, locks and the
// effects of a job on the cluster are outside this finite model.
import assert from 'node:assert/strict';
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
  const tree = new Parser(tokens, ['steps', 'needs', 'jobs'], [always]).parse();
  return context => new Evaluator(tree, JSON.parse(JSON.stringify(context), data.reviver),
    new Map([['always', always]])).evaluate().coerceString();
}

function* combinations([key, ...keys], values, state = {}) {
  if (!key) return yield state;
  for (const value of values) yield* combinations(keys, values, { ...state, [key]: value });
}

test('all image builds agree on every combination of change and release signals', () => {
  const required = expression(jobs['check-releases'].outputs['build-required']);
  const builds = ['build', 'build-images', 'build-sandbox-template', 'build-sandboxd', 'xcresult-processor-release-key'];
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
  const builds = ['build', 'build-images', 'build-sandbox-template', 'build-sandboxd', 'xcresult-processor-release-key'];
  for (const state of combinations([...builds, 'xcresult-processor-mirror'], results)) {
    for (const { infra, tagged, hotfix } of combinations(['infra', 'tagged', 'hotfix'], flags)) {
      const needs = Object.fromEntries(Object.entries(state).map(([name, result]) => [name, { result }]));
      needs['xcresult-processor-release-key'].outputs = { reuse_digest: 'sha256:abc' };
      needs['build-xcresult-processor-release'] = { result: 'skipped' };
      needs.release = { outputs: { 'infra-tagged': tagged } };
      needs['check-releases'] = { outputs: { 'infra-should-release': infra, 'is-hotfix': hotfix } };
      const ready = (infra !== 'true' || tagged === 'true') && builds.every(name => state[name] === 'success') &&
        !['failure', 'cancelled'].includes(state['xcresult-processor-mirror']);
      assert.deepEqual([queue({ needs }), bypass({ needs })],
        [String(ready && hotfix === 'false'), String(ready && hotfix === 'true')], JSON.stringify(needs));
    }
  }
  for (const keyResult of results) {
    for (const buildResult of results) {
      for (const reuse of ['', 'sha256:abc']) {
        for (const { infra, tagged, hotfix } of combinations(['infra', 'tagged', 'hotfix'], flags)) {
          const needs = {
            build: { result: 'success' },
            'build-images': { result: 'success' },
            'build-sandbox-template': { result: 'success' },
            'build-sandboxd': { result: 'success' },
            'xcresult-processor-release-key': { result: keyResult, outputs: { reuse_digest: reuse } },
            'build-xcresult-processor-release': { result: buildResult },
            'xcresult-processor-mirror': { result: 'skipped' },
            release: { outputs: { 'infra-tagged': tagged } },
            'check-releases': { outputs: { 'infra-should-release': infra, 'is-hotfix': hotfix } },
          };
          const ready = (infra !== 'true' || tagged === 'true') &&
            keyResult === 'success' && (reuse !== '' || buildResult === 'success');
          assert.deepEqual([queue({ needs }), bypass({ needs })],
            [String(ready && hotfix === 'false'), String(ready && hotfix === 'true')], JSON.stringify(needs));
        }
      }
    }
  }
});

test('a queue decision is valid only if the guard finished successfully', () => {
  const canary = expression(jobs.canary.if);
  const needs = Object.fromEntries(jobs.canary.needs.map(name => [name, { result: 'success' }]));
  needs['xcresult-processor-release-key'].outputs = { reuse_digest: '' };
  for (const result of results) for (const proceed of flags) {
    needs['canary-queue'] = { result, outputs: { proceed } };
    assert.equal(canary({ needs }), String(result === 'success' && proceed === 'true'), `proceed=${proceed} → ${result}`);
  }
});

test('production requires a successful canary that actually deployed, unless explicitly routed to hotfix', () => {
  const promote = expression(jobs.production.if);
  const stage = expression(workflow('server-canary-stage').on.workflow_call.outputs.deployed.value);
  const needs = Object.fromEntries(jobs.production.needs.map(name => [name, { result: 'success' }]));
  needs['xcresult-processor-release-key'].outputs = { reuse_digest: '' };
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
