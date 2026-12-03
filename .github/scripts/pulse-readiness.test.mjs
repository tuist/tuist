import assert from 'node:assert/strict';
import {execFileSync, spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, writeFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import test from 'node:test';

test('managed product configuration scopes Pulse to each environment\'s Tuist account', () => {
  for (const environment of ['staging', 'canary', 'production']) {
    const yaml = execFileSync('helm', ['template', 'tuist', 'infra/helm/tuist',
      '-f', 'infra/helm/tuist/values-managed-common.yaml',
      '-f', `infra/helm/tuist/values-managed-${environment}.yaml`,
      '-f', 'infra/helm/tuist/values-ci.yaml']);
    const objects = JSON.parse(execFileSync('yq', ['ea', '-o=json', '-I=0', '[.]', '-'], {input: yaml})).filter(Boolean);
    const server = objects.find(object => object.kind === 'Deployment' &&
      object.metadata.labels?.['app.kubernetes.io/component'] === 'server');
    const container = server.spec.template.spec.containers.find(container => container.name === 'server');
    const pulseEnv = container.env.filter(variable => variable.name.startsWith('TUIST_PULSE_'));
    // A repeated name would let a later entry silently override the asserted one.
    assert.equal(new Set(pulseEnv.map(variable => variable.name)).size, pulseEnv.length, environment);
    const connection = Object.fromEntries(pulseEnv.map(variable => [variable.name, variable.value]));
    // The tuist account is 2 in staging and 3 in production; canary has no reader.
    const accountID = {staging: '2', production: '3'}[environment];
    assert.deepEqual(connection, accountID ? {
      TUIST_PULSE_ACCOUNT_ID: accountID,
      TUIST_PULSE_URL: 'http://pulse.observability.svc.cluster.local:4000',
    } : {}, environment);
    const secret = objects.find(object => object.kind === 'ExternalSecret' &&
      object.spec.data?.some(source => source.secretKey === 'TUIST_PULSE_TOKEN'));
    if (!accountID) {
      assert.equal(secret, undefined);
    } else {
      assert.ok(secret, `${environment}: no ExternalSecret syncs TUIST_PULSE_TOKEN`);
      assert.ok(container.envFrom.some(source => source.secretRef?.name === secret.spec.target.name));
      assert.equal(secret.spec.data.find(source => source.secretKey === 'TUIST_PULSE_TOKEN').remoteRef.key,
        'PULSE_TOKEN/password');
      assert.equal(secret.spec.target.template.data.TUIST_PULSE_TOKEN, '{{ .TUIST_PULSE_TOKEN | trim }}');
    }
  }
});

test('routine deployment gates on a ready Pulse release and still deploys collectors without one', () => {
  const work = mkdtempSync(join(tmpdir(), 'pulse-readiness-'));
  try {
    writeFileSync(join(work, 'kubectl'), `#!/usr/bin/env node
const args = process.argv.slice(2);
const scenario = process.env.SCENARIO;
const get = args.indexOf('get');
const kind = args[get + 1];
const name = args[get + 2];
if (get < 0 || /^secrets?$/i.test(kind)) process.exit(99);
if (kind === 'externalsecret') {
  if (scenario === 'ingest login missing') process.exit(1);
  console.log(JSON.stringify({spec:{target:{template:{data:{passwd:'', 'ingest-username':'tuist', 'ingest-password':''}}}},
    status:{conditions:[{type:'Ready', status:scenario === 'ingest login unready' ? 'False' : 'True'}]}}));
  process.exit(0);
}
const cluster = scenario.startsWith('cluster');
// Another release is ignored: only the pulse release is Pulse.
const installed = !['none', 'other release', 'ingest login missing', 'ingest login unready'].includes(scenario);
const exists = workload => installed && (cluster ? workload.startsWith('pulse-') : workload === 'pulse') &&
  !(scenario === 'cluster metasrv missing' && workload === 'pulse-metasrv');
if (args.includes('--ignore-not-found')) {
  if (exists(name)) console.log(kind + '.apps/' + name);
  process.exit(0);
}
if (!exists(name)) process.exit(1);
let replicas = name === 'pulse-frontend' ? 2 : cluster ? 3 : 1;
if (scenario === 'cluster datanode scaled down' && name === 'pulse-datanode') replicas -= 1;
if (scenario === 'standalone scaled up') replicas += 1;
const value = {
  kind:kind === 'statefulset' ? 'StatefulSet' : 'Deployment',
  metadata:{name,generation:2,annotations:{'meta.helm.sh/release-name':'pulse','meta.helm.sh/release-namespace':'observability'}},
  spec:{replicas,template:{spec:{containers:[{image:/-(etcd|kafka)$/.test(name) ? 'docker.io/apache/kafka:4.3.2' : 'ghcr.io/tuist/pulse:1.3.0-12'}]}}},
  status:{observedGeneration:2,updatedReplicas:replicas,readyReplicas:replicas,currentRevision:'r2',updateRevision:'r2'}
};
const image = value.spec.template.spec.containers;
if (scenario === 'standalone unready' || scenario === 'cluster frontend unready' && name === 'pulse-frontend') value.status.readyReplicas -= 1;
if (scenario === 'cluster kafka revision' && name === 'pulse-kafka' || scenario === 'standalone revision') value.status.currentRevision = 'r1';
if (scenario === 'cluster metasrv upstream image' && name === 'pulse-metasrv' || scenario === 'standalone upstream image') image[0].image = 'docker.io/example/database:1.3.0';
if (scenario === 'standalone digest-only image') image[0].image = 'ghcr.io/tuist/pulse@sha256:' + 'a'.repeat(64);
if (scenario === 'standalone canary image') image[0].image = 'ghcr.io/tuist/pulse:1.44.0-canary.3';
if (scenario === 'cluster stable image') image[0].image = 'ghcr.io/tuist/pulse:1.44.0';
if (scenario === 'standalone unknown prerelease') image[0].image = 'ghcr.io/tuist/pulse:1.44.0-beta.1';
if (scenario === 'standalone sidecar') image.push({image:'busybox:1.37.0'});
if (scenario === 'owner') value.metadata.annotations['meta.helm.sh/release-name'] = 'other';
if (scenario === 'stale generation') value.status.observedGeneration = 1;
console.log(JSON.stringify(value));
`, {mode:0o755});
    // Execute the real server-deployment step, including its chart guard.
    const step = execFileSync('yq', ['-r', '.jobs.observability-install.steps[] | select(.name == "Gate collectors on the currently deployed backend").run', '.github/workflows/server-deployment.yml'], {encoding:'utf8'});
    assert.ok(step.includes('pulse-readiness.sh'));
    const accepted = {none: /no Pulse backend installed/, 'other release': /no Pulse backend installed/,
      standalone: /Pulse standalone backend ready/, cluster: /Pulse cluster backend ready/,
      'standalone canary image': /Pulse standalone backend ready/, 'cluster stable image': /Pulse cluster backend ready/};
    for (const environment of ['staging', 'canary', 'production']) {
      for (const scenario of [...Object.keys(accepted), 'standalone unready', 'standalone scaled up', 'standalone revision',
        'standalone upstream image', 'standalone digest-only image', 'standalone unknown prerelease', 'standalone sidecar', 'owner', 'stale generation',
        'cluster frontend unready', 'cluster kafka revision', 'cluster metasrv upstream image',
        'cluster metasrv missing', 'cluster datanode scaled down']) {
        const result = spawnSync('bash', ['-c', step], {encoding:'utf8', env:{...process.env,
          PATH:`${work}:${process.env.PATH}`, SCENARIO:scenario, DEPLOY_ENV:environment,
          OBSERVABILITY_NAMESPACE:'observability', OBSERVABILITY_CHART_PATH:'infra/helm/k8s-monitoring'}});
        const output = `${environment}/${scenario}: ${result.stdout}${result.stderr}`;
        assert.equal(result.status === 0, scenario in accepted, output);
        if (scenario in accepted) assert.match(result.stdout, accepted[scenario], output);
      }
    }
    // Collectors that write to Pulse need its ingest login before Helm runs.
    const chart = join(work, 'chart');
    execFileSync('mkdir', ['-p', chart]);
    execFileSync('cp', ['infra/helm/k8s-monitoring/Chart.yaml', chart]);
    writeFileSync(join(chart, 'values-staging.yaml'), 'name: pulse-dashboard-auth\n');
    for (const scenario of ['none', 'ingest login missing', 'ingest login unready']) {
      const result = spawnSync('bash', ['-c', step], {encoding:'utf8', env:{...process.env,
        PATH:`${work}:${process.env.PATH}`, SCENARIO:scenario, DEPLOY_ENV:'staging',
        OBSERVABILITY_NAMESPACE:'observability', OBSERVABILITY_CHART_PATH:chart}});
      assert.equal(result.status === 0, scenario === 'none', `${scenario}: ${result.stdout}${result.stderr}`);
    }
  } finally { rmSync(work, {recursive:true, force:true}); }
});

test('staging reader inspection withholds runtime output and emits only typed metadata', () => {
  const work = mkdtempSync(join(tmpdir(), 'pulse-inspection-'));
  try {
    writeFileSync(join(work, 'kubectl'), `#!/usr/bin/env node
const args = process.argv.slice(2);
const scenario = process.env.SCENARIO;
if (args.includes('deployments')) {
  console.log('NAME IMAGES\\nserver ghcr.io/tuist/tuist:sha-fixture');
} else if (args.includes('pods')) {
  console.log(JSON.stringify({items:scenario === 'no ready reader' ? [] : [{metadata:{name:'server-1'},
    status:{conditions:[{type:'Ready',status:'True'}]}}]}));
} else if (args.includes('exec')) {
  const canary = 'synthetic-secret-must-not-appear';
  console.log('runtime startup ' + canary);
  console.error('runtime diagnostic ' + canary);
  if (scenario === 'RPC failure') process.exit(1);
  const record = {account_id:11,enrolled_account_id:null,pulse_reader_available:false,
    expected_endpoint:false,pulse_flag:true,password:canary,url:'https://user:'+canary+'@example.invalid'};
  if (scenario === 'untyped metadata') record.account_id=canary;
  console.log('STAGING_READER_INSPECTION=' + JSON.stringify(record));
  if (scenario === 'duplicate metadata') console.log('STAGING_READER_INSPECTION=' + JSON.stringify(record));
} else process.exit(99);
`, {mode:0o755});
    writeFileSync(join(work, 'helm'), '#!/bin/sh\necho \'[{"revision":7,"chart":"pulse-1.39.0","status":"deployed"}]\'\n', {mode:0o755});
    const step = execFileSync('yq', ['-r', '.jobs.deploy.steps[] | select(.name == "Inspect staging reader identity without changing enrollment").run', '.github/workflows/pulse-deployment.yml'], {encoding:'utf8'});
    for (const scenario of ['ready', 'RPC failure', 'untyped metadata', 'duplicate metadata', 'no ready reader']) {
      execFileSync('mkdir', ['-p', join(work, 'pulse-deploy')]);
      const result = spawnSync('bash', ['-c', step], {encoding:'utf8', env:{...process.env,
        PATH:`${work}:${process.env.PATH}`, SCENARIO:scenario, DEPLOY_ENV:'staging', RUNNER_TEMP:work}});
      assert.equal(result.status === 0, scenario === 'ready', scenario);
      assert.ok(!`${result.stdout}${result.stderr}`.includes('synthetic-secret-must-not-appear'), scenario);
      if (scenario === 'ready') {
        assert.ok(result.stdout.includes('"account_id": 11'));
        assert.ok(result.stdout.includes('"pulse_flag": true'));
        assert.ok(!result.stdout.includes('password'));
        assert.ok(!result.stdout.includes('https://'));
      }
    }
  } finally { rmSync(work, {recursive:true, force:true}); }
});

test('Pulse preflight works without Namespace reads and preserves existing ingest identities', () => {
  const work = mkdtempSync(join(tmpdir(), 'pulse-preflight-'));
  try {
    execFileSync('mkdir', ['-p', join(work, 'pulse-deploy')]);
    writeFileSync(join(work, 'pulse-deploy/resources.json'), '[]');
    writeFileSync(join(work, 'kubectl'), `#!/usr/bin/env node
const args = process.argv.slice(2);
const get = args.indexOf('get');
const kind = args[get + 1];
if (args.includes('wait') || args.includes('--raw') || kind === 'storageclass') process.exit(0);
if (kind === 'namespace' || kind === 'namespaces') {
  console.error('Forbidden: the scoped deployer cannot read Namespace objects');
  process.exit(1);
}
if (kind === 'externalsecret') process.exit(process.env.AUTH_EXISTS === 'true' ? 0 : 1);
if (kind === 'statefulset') process.exit(0);
if (['configmaps', 'externalsecrets', 'pods'].includes(kind)) {
  console.log(JSON.stringify({items:[]}));
} else if (kind === 'nodes') {
  console.log(JSON.stringify({items:[0,1].map(i => ({metadata:{name:'general-'+i},
    status:{allocatable:{cpu:'4',memory:'8Gi',pods:'20'},conditions:[{type:'Ready',status:'True'}]}}))}));
} else process.exit(99);
`, {mode:0o755});
    const step = execFileSync('yq', ['-r', '.jobs.deploy.steps[] | select(.name == "Check prerequisites, ownership and capacity before creating backend resources").run', '.github/workflows/pulse-deployment.yml'], {encoding:'utf8'});
    for (const [dashboard, authExists, accepted] of [
      ['true', 'true', true], ['false', 'true', false], ['false', 'false', true],
    ]) {
      const result = spawnSync('bash', ['-c', step], {encoding:'utf8', env:{...process.env,
        PATH:`${work}:${process.env.PATH}`, DASHBOARD_ENABLED:dashboard,
        AUTH_EXISTS:authExists, RUNNER_TEMP:work}});
      const output = result.stdout + result.stderr;
      assert.equal(result.status === 0, accepted, output);
      if (accepted) assert.match(output, /PASS:.*planned\/pending pods fit/);
      else assert.match(output, /Cannot remove the identities collectors and readers use/);
    }
  } finally { rmSync(work, {recursive:true, force:true}); }
});
