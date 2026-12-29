import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const scripts = dirname(fileURLToPath(import.meta.url));
const root = join(scripts, '../..');
const versionScript = join(scripts, 'sandbox-image-version.sh');
const daemonVersionScript = join(scripts, 'sandboxd-image-version.sh');
const tagScript = join(scripts, 'sandbox-live-image-tag.sh');
const rootfsSourceScript = join(scripts, 'sandbox-rootfs-source.sh');
const image = 'ghcr.io/tuist/tuist-sandbox-template';
const daemonImage = 'ghcr.io/tuist/sandboxd';
const env = { ...process.env, GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null' };

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'sandbox-deploy-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function git(dir, ...args) {
  const result = spawnSync('git', args, { cwd: dir, env, encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  return result.stdout.trim();
}

function repository(t) {
  const dir = fixture(t);
  git(dir, 'init', '-q');
  git(dir, 'config', 'user.email', 'test@example.invalid');
  git(dir, 'config', 'user.name', 'Sandbox test');
  git(dir, 'config', 'commit.gpgsign', 'false');
  return dir;
}

function commit(dir, path, contents) {
  mkdirSync(dirname(join(dir, path)), { recursive: true });
  writeFileSync(join(dir, path), contents);
  git(dir, 'add', path);
  git(dir, 'commit', '-qm', path);
  return git(dir, 'rev-parse', 'HEAD');
}

function version(dir, script = versionScript) {
  const result = spawnSync('bash', [script], { cwd: dir, env, encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  return result.stdout.trim();
}

test('unrelated server changes reuse the published template version', (t) => {
  const dir = repository(t);
  const sha = commit(dir, 'infra/sandbox-image/Dockerfile', 'FROM scratch');
  commit(dir, 'server/app.ex', 'server change');
  assert.equal(version(dir), `sha-${sha.slice(0, 12)}`);
});

test('documentation changes reuse the template, guest skills do not', (t) => {
  const dir = repository(t);
  const sha = commit(dir, 'infra/sandbox-image/Dockerfile', 'FROM scratch');
  for (const path of ['infra/sandbox-image/AGENTS.md', 'infra/sandbox-image/CLAUDE.md', 'infra/amp-orbs/README.md',
    'infra/claude-code-runners/README.md', 'infra/sandbox-image/remote-execution.md']) {
    commit(dir, path, path);
    assert.equal(version(dir), `sha-${sha.slice(0, 12)}`, path);
  }
  const skill = commit(dir, 'infra/sandbox-image/agent-home/skills/example/SKILL.md', 'skill');
  assert.equal(version(dir), `sha-${skill.slice(0, 12)}`);
});

test('the rootfs source ignores the tools drive binaries and the Tuist CLI pin', (t) => {
  const dir = repository(t);
  const sha = commit(dir, 'infra/sandbox-image/Dockerfile', 'FROM scratch');
  for (const path of ['infra/sandbox-image/cmd/sbx-agent/main.go', 'infra/sandbox-image/cmd/sbx-worker/main.go',
    'infra/sandbox-image/internal/guest/guest_linux.go', 'infra/sandbox-image/internal/toolsdrive/toolsdrive.go',
    'infra/sandbox-image/cmd/sbx-imagebuild/main_test.go', 'infra/sandbox-image/AGENTS.md', 'infra/amp-orbs/Dockerfile',
    'infra/sandbox-image/tuist-cli.env']) {
    commit(dir, path, path);
    assert.equal(version(dir, rootfsSourceScript), `sha-${sha.slice(0, 12)}`, path);
  }
  for (const path of ['infra/sandbox-image/Dockerfile', 'infra/sandbox-image/agent-home/skills/x/SKILL.md',
    'infra/sandbox-image/internal/imagebuild/build.go', 'infra/sandbox-image/ci-guest-image']) {
    const changed = commit(dir, path, `${path} changed`);
    assert.equal(version(dir, rootfsSourceScript), `sha-${changed.slice(0, 12)}`, path);
  }
});

test('image, bootstrap and publisher changes each select a new template', (t) => {
  const dir = repository(t);
  for (const path of ['infra/sandbox-image/Dockerfile', 'infra/sandbox-image/orb-bootstrap.sh', 'infra/amp-orbs/Dockerfile', 'infra/claude-code-runners/Dockerfile',
    '.github/workflows/sandbox-image.yml', '.github/scripts/sandbox-image-version.sh']) {
    const sha = commit(dir, path, path);
    assert.equal(version(dir), `sha-${sha.slice(0, 12)}`);
  }
});

test('an older deployment selects its own source, not a newer branch or tag', (t) => {
  const dir = repository(t);
  const original = commit(dir, 'infra/sandbox-image/Dockerfile', 'old');
  const target = commit(dir, 'server/app.ex', 'server');
  commit(dir, 'infra/sandbox-image/Dockerfile', 'new');
  git(dir, 'tag', 'newer-template');
  git(dir, 'checkout', '--detach', target);
  assert.equal(version(dir), `sha-${original.slice(0, 12)}`);
});

test('missing template history fails instead of producing an invalid tag', (t) => {
  const dir = repository(t);
  commit(dir, 'server/app.ex', 'no template');
  const result = spawnSync('bash', [versionScript], { cwd: dir, env, encoding: 'utf8' });
  assert.notEqual(result.status, 0);
  assert.equal(result.stdout, '');
});

test('unrelated server, template and daemon documentation changes reuse the published daemon', (t) => {
  const dir = repository(t);
  const sha = commit(dir, 'infra/sandboxd/cmd/sandboxd/main.go', 'package main');
  for (const path of ['server/app.ex', 'infra/sandbox-image/Dockerfile', '.github/workflows/sandbox-image.yml',
    'infra/runner-cache/archive.go', 'infra/sandboxd/AGENTS.md', 'infra/sandboxd/validation/README.md']) {
    commit(dir, path, path);
  }
  assert.equal(version(dir, daemonVersionScript), `sha-${sha.slice(0, 12)}`);
});

test('daemon source, image and publisher changes each select a new daemon', (t) => {
  const dir = repository(t);
  for (const path of ['infra/sandboxd/cmd/sandboxd/main.go', 'infra/sandboxd/internal/vm/vm.go', 'infra/sandboxd/Dockerfile',
    'infra/sandboxd/go.sum', 'infra/sandboxd/validation/validate-job.sh', 'infra/runner-cache/sparse/sparse.go',
    'infra/runner-cache/go.mod', '.github/workflows/sandboxd-image.yml',
    '.github/scripts/sandboxd-image-version.sh']) {
    const sha = commit(dir, path, path);
    assert.equal(version(dir, daemonVersionScript), `sha-${sha.slice(0, 12)}`);
  }
});

test('an older deployment selects its own daemon source, not a newer branch', (t) => {
  const dir = repository(t);
  const original = commit(dir, 'infra/sandboxd/Dockerfile', 'old');
  const target = commit(dir, 'server/app.ex', 'server');
  commit(dir, 'infra/sandboxd/Dockerfile', 'new');
  git(dir, 'checkout', '--detach', target);
  assert.equal(version(dir, daemonVersionScript), `sha-${original.slice(0, 12)}`);
});

test('missing daemon history fails instead of producing an invalid tag', (t) => {
  const dir = repository(t);
  commit(dir, 'infra/sandboxd/AGENTS.md', 'documentation only');
  const result = spawnSync('bash', [daemonVersionScript], { cwd: dir, env, encoding: 'utf8' });
  assert.notEqual(result.status, 0);
  assert.equal(result.stdout, '');
});

function selectTag(t, { container = 'template', repository = image, current = `${repository}:sha-aaaaaaaaaaaa`, requested = '', status = '0' } = {}) {
  const dir = fixture(t);
  const calls = join(dir, 'calls');
  writeFileSync(join(dir, 'kubectl'), '#!/bin/sh\nprintf "%s\\n" "$@" > "$CALLS"\nprintf "%s" "$CURRENT_IMAGE"\nexit "$KUBE_STATUS"\n', { mode: 0o755 });
  const result = spawnSync('bash', [tagScript, 'custom-sandboxes', 'custom-sandboxd', container, `${repository}:sha-000000000000`, requested], {
    env: { ...env, PATH: `${dir}:${env.PATH}`, CALLS: calls, CURRENT_IMAGE: current, KUBE_STATUS: status },
    encoding: 'utf8',
  });
  return { ...result, calls };
}

test('published or explicit tag wins even on a first installation', (t) => {
  const result = selectTag(t, { requested: 'sha-bbbbbbbbbbbb', status: '1' });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), 'sha-bbbbbbbbbbbb');
});

test('server-only rollback preserves the live template and daemon instead of the chart pins', (t) => {
  for (const [container, repository] of [['template', image], ['sandboxd', daemonImage]]) {
    const result = selectTag(t, { container, repository });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout.trim(), 'sha-aaaaaaaaaaaa');
    const calls = readFileSync(result.calls, 'utf8');
    assert.match(calls, /-n\ncustom-sandboxes\nget\ndaemonset\ncustom-sandboxd\n/);
    assert.ok(calls.includes(`.initContainers[?(@.name=="${container}")].image`), calls);
    assert.ok(calls.includes(`.spec.containers[?(@.name=="${container}")].image`), calls);
  }
});

test('the daemon cannot be preserved from the template repository', (t) => {
  const result = selectTag(t, { container: 'sandboxd', repository: daemonImage, current: `${image}:sha-aaaaaaaaaaaa` });
  assert.notEqual(result.status, 0);
  assert.equal(result.stdout, '');
});

test('missing live template or a failed cluster read blocks a server-only re-promotion', (t) => {
  for (const options of [{ current: '' }, { status: '1' }]) {
    const result = selectTag(t, options);
    assert.notEqual(result.status, 0);
    assert.equal(result.stdout, '');
  }
});

test('unexpected repositories and mutable or malformed tags fail closed', (t) => {
  for (const options of [
    { current: 'other.invalid/template:sha-aaaaaaaaaaaa' },
    { current: `${image}:latest` },
    { requested: 'latest' },
    { requested: 'sha-abcdef,server.enabled=false' },
  ]) {
    const result = selectTag(t, options);
    assert.notEqual(result.status, 0);
    assert.equal(result.stdout, '');
  }
});

test('template- and daemon-only changes enter the same deployable-path gate as server changes', () => {
  const workflow = readFileSync(join(scripts, '../workflows/server-production-deployment.yml'), 'utf8');
  const filter = workflow.match(/deployable_paths=.*?grep -E '([^']+)'/s)?.[1];
  assert.ok(filter, 'production deployment path filter exists');
  for (const path of ['infra/sandbox-image/Dockerfile', 'infra/sandbox-image/orb-bootstrap.sh', 'infra/amp-orbs/Dockerfile', 'infra/claude-code-runners/Dockerfile',
    '.github/workflows/sandbox-image.yml', '.github/scripts/sandbox-image-version.sh',
    '.github/scripts/sandbox-live-image-tag.sh', '.github/scripts/sandbox-image-exists.sh', 'server/app.ex',
    'infra/sandboxd/cmd/sandboxd/main.go', 'infra/sandboxd/Dockerfile', '.github/workflows/sandboxd-image.yml',
    '.github/scripts/sandboxd-image-version.sh',
    '.github/workflows/server-production-stage.yml', 'infra/marketing-cache/worker.mjs',
    'infra/marketing-cache/routes.mjs', 'infra/flux/cloudflare-config/marketing-worker.mjs',
    'infra/certificate-trust/policy.json', 'infra/certificate-trust/pem-store.sh',
    'infra/helm/shard-storage-rustfs/values-production-gra.yaml', 'infra/helm/shard-storage/values.yaml',
    'infra/helm/cnpg-cluster/values.yaml', 'infra/helm/xcresult-processor/values.yaml',
    'infra/helm/runner-nodes/values.yaml', 'infra/helm/rack-nodes/values.yaml']) {
    const result = spawnSync('grep', ['-E', filter], { input: `${path}\n`, encoding: 'utf8' });
    assert.equal(result.status, 0, `${path} must trigger deployment`);
  }
  assert.equal(spawnSync('grep', ['-E', filter], { input: 'cli/README.md\n' }).status, 1);
  assert.equal(spawnSync('grep', ['-E', filter], { input: 'infra/helm/mdm/values.yaml\n' }).status, 1);
});

test('publisher reuses existing images and builds only on a manifest-not-found response', (t) => {
  const dir = fixture(t);
  writeFileSync(join(dir, 'docker'), '#!/bin/sh\nprintf "%s" "$DOCKER_ERROR" >&2\nexit "$DOCKER_STATUS"\n', { mode: 0o755 });
  for (const [status, error, expected] of [
    ['0', '', 'true'],
    ['1', `ERROR: ${image}:sha-aaaaaaaaaaaa: not found`, 'false'],
    ['1', 'manifest unknown', 'false'],
    ['1', 'unauthorized: authentication required', null],
    ['1', 'dial tcp: network is unreachable', null],
    ['1', 'unexpected status: 503 Service Unavailable', null],
  ]) {
    const result = spawnSync('bash', [join(scripts, 'sandbox-image-exists.sh'), `${image}:sha-aaaaaaaaaaaa`], {
      env: { ...env, PATH: `${dir}:${env.PATH}`, DOCKER_ERROR: error, DOCKER_STATUS: status },
      encoding: 'utf8',
    });
    if (expected === null) {
      assert.notEqual(result.status, 0, error);
      assert.equal(result.stdout, '');
    } else {
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout.trim(), expected);
    }
  }
});

function workflow(name) {
  const result = spawnSync('yq', ['-o=json', '.', join(scripts, '../workflows', name)], { encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  return JSON.parse(result.stdout);
}

test('remote execution waits for the gateway without requiring OnDelete workers to update', () => {
  const deploy = workflow('remote-execution-deployment.yml').jobs.deploy;
  const upgrade = deploy.steps.find((s) => s.name === 'helm upgrade --install').run;
  assert.match(upgrade, /--atomic\b/);
  assert.match(upgrade, /--wait=legacy\b/);
});

test('all production legs require publication and promote the same template and daemon', () => {
  const jobs = workflow('server-production-deployment.yml').jobs;
  assert.equal(jobs['build-sandbox-template'].uses, './.github/workflows/sandbox-image.yml');
  assert.equal(jobs['build-sandbox-template'].if, jobs.build.if);
  assert.equal(jobs['build-sandboxd'].uses, './.github/workflows/sandboxd-image.yml');
  assert.equal(jobs['build-sandboxd'].if, jobs.build.if);
  assert.equal(jobs['build-sandboxd'].with.commit_sha, '${{ github.sha }}');
  for (const name of ['canary', 'production', 'production-hotfix']) {
    assert.ok(jobs[name].needs.includes('build-sandbox-template'), name);
    assert.match(jobs[name].if, /needs\.build-sandbox-template\.result == 'success'/, name);
    assert.equal(jobs[name].with.sandbox_template_image_tag, '${{ needs.build-sandbox-template.outputs.image_tag }}', name);
    assert.ok(jobs[name].needs.includes('build-sandboxd'), name);
    assert.match(jobs[name].if, /needs\.build-sandboxd\.result == 'success'/, name);
    assert.equal(jobs[name].with.sandboxd_image_tag, '${{ needs.build-sandboxd.outputs.image_tag }}', name);
  }
  assert.ok(jobs.production.needs.includes('canary'));
  // Each stage hands the same tags to every deploy inside it.
  const canary = workflow('server-canary-stage.yml').jobs;
  const production = workflow('server-production-stage.yml').jobs;
  for (const leg of [canary.canary, canary['remote-execution-canary'], production.production, production['remote-execution']]) {
    const tag = leg.with.sandbox_template_image_tag ?? leg.with.template_image_tag;
    assert.equal(tag, '${{ inputs.sandbox_template_image_tag }}');
    assert.equal(leg.with.sandboxd_image_tag, '${{ inputs.sandboxd_image_tag }}');
  }
  assert.equal(canary['acceptance-tests'].needs, 'canary');
  const deploy = workflow('server-deployment.yml');
  assert.ok(deploy.on.workflow_dispatch.inputs.sandbox_template_image_tag);
  assert.ok(deploy.on.workflow_call.inputs.sandbox_template_image_tag);
  assert.match(deploy.jobs['build-sandbox-template'].if, /inputs\.image_tag == ''/);
  assert.match(deploy.jobs['build-sandbox-template'].if, /inputs\.sandbox_template_image_tag == ''/);
  assert.ok(deploy.jobs.deploy.needs.includes('build-sandbox-template'));
  assert.match(deploy.jobs.deploy.if, /needs\.build-sandbox-template\.result == 'success'/);
  assert.ok(deploy.on.workflow_dispatch.inputs.sandboxd_image_tag);
  assert.ok(deploy.on.workflow_call.inputs.sandboxd_image_tag);
  assert.equal(deploy.jobs['build-sandboxd'].uses, './.github/workflows/sandboxd-image.yml');
  assert.match(deploy.jobs['build-sandboxd'].if, /inputs\.image_tag == ''/);
  assert.match(deploy.jobs['build-sandboxd'].if, /inputs\.sandboxd_image_tag == ''/);
  assert.ok(deploy.jobs.deploy.needs.includes('build-sandboxd'));
  assert.match(deploy.jobs.deploy.if, /needs\.build-sandboxd\.result == 'success' \|\| needs\.build-sandboxd\.result == 'skipped'/);
  assert.equal(deploy.jobs.deploy.env.SANDBOXD_IMAGE_TAG, '${{ inputs.sandboxd_image_tag || needs.build-sandboxd.outputs.image_tag }}');
});

test('PR builds cannot publish; reusable publishers return the built version', () => {
  for (const name of ['sandbox-image.yml', 'sandboxd-image.yml']) {
    assertPublisher(name);
  }
});

function assertPublisher(name) {
  const publisher = workflow(name);
  assert.ok(publisher.on.workflow_dispatch !== undefined, name);
  assert.ok(publisher.on.pull_request, name);
  assert.equal(publisher.permissions.packages, 'read');
  assert.equal(publisher.jobs.test.permissions, undefined);
  assert.equal(publisher.jobs.build.if, "github.event_name != 'pull_request'");
  assert.equal(publisher.jobs.build.permissions.packages, 'write');
  // The tag resolves first so the publish lock can be keyed on it.
  assert.equal(publisher.jobs.build.needs, 'version', name);
  assert.equal(publisher.jobs.version.if, "github.event_name != 'pull_request'", name);
  assert.match(publisher.jobs.build.concurrency.group, /-\$\{\{ needs\.version\.outputs\.published == 'true' && format\('reuse-\{0\}-\{1\}', github\.run_id, github\.run_attempt\) \|\| needs\.version\.outputs\.image_tag \}\}$/, name);
  assert.equal(publisher.jobs.build.outputs.image_tag, '${{ needs.version.outputs.image_tag }}', name);
  assert.equal(publisher.on.workflow_call.outputs.image_tag.value, '${{ jobs.build.outputs.image_tag }}');
  const build = publisher.jobs.build.steps.find((s) => s.uses?.startsWith('docker/build-push-action@') && s.with.push === true);
  assert.equal(build.if, "steps.existing.outputs.exists != 'true'");
  assert.equal(build.with.tags, '${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}:${{ needs.version.outputs.image_tag }}');
  for (const step of publisher.jobs.test.steps) {
    assert.notEqual(step.with?.push, true, `${name} test job must not publish`);
  }
}

test('publishers attest every image they push, and deploys verify the images they roll out', () => {
  for (const [name, builders, published] of [
    ['sandbox-image.yml', ['build', 'build-ci', 'build-android'], 7],
    ['sandboxd-image.yml', ['build'], 1],
  ]) {
    const publisher = workflow(name);
    const attest = publisher.jobs.attest;
    assert.deepEqual([attest.needs].flat(), builders, name);
    assert.deepEqual(attest.permissions, { 'id-token': 'write', attestations: 'write' });
    const subjects = attest.steps.map((s) => s.with['subject-digest']);
    let pushCount = 0;
    for (const job of builders) {
      const builder = publisher.jobs[job];
      assert.equal(builder.permissions['id-token'], undefined, `${name} ${job} must not sign`);
      const pushes = builder.steps.filter((s) => s.with?.push === true);
      pushCount += pushes.length;
      for (const push of pushes) {
        const output = Object.entries(builder.outputs)
          .find(([, value]) => value === `\${{ steps.${push.id}.outputs.digest }}`)?.[0];
        assert.ok(output, `${name}: ${push.name ?? push.id} exposes its digest`);
        assert.ok(subjects.includes(`\${{ needs.${job}.outputs.${output} }}`), `${name}: ${job}.${output} is attested`);
      }
    }
    assert.equal(pushCount, published, name);
  }
  for (const [name, images] of [
    ['server-deployment.yml', ['tuist-sandbox-template:', 'sandboxd:']],
    ['remote-execution-deployment.yml', ['tuist-sandbox-template:', 'tuist-remote-execution:', 'sandboxd:']],
  ]) {
    const steps = workflow(name).jobs.deploy.steps;
    const verify = steps.findIndex((s) => s.name === 'Verify sandbox image provenance');
    const kubeconfig = steps.findIndex((s) => /kubeconfig/i.test(s.name ?? ''));
    assert.ok(verify >= 0 && (kubeconfig < 0 || verify < kubeconfig), name);
    for (const image of images) assert.match(steps[verify].run, new RegExp(`verify "tuist/${image}`), `${name} ${image}`);
    assert.match(steps[verify].run, /--signer-workflow "\$GITHUB_REPOSITORY\/\.github\/workflows\/\$workflow"/);
  }
});

const digestOf = (char) => `sha256:${char.repeat(64)}`;

// Runs a deploy workflow's verify step with a gh that attests what `attested`
// (reference without ghcr.io/tuist/ to digests) names.
function verifyImages(t, name, attested, overrides = {}) {
  const dir = fixture(t);
  writeFileSync(join(dir, 'attested.json'), JSON.stringify(attested));
  writeFileSync(join(dir, 'gh'), `#!/bin/sh
echo "$*" >> "${dir}/calls"
jq -ce --arg ref "\${3#oci://ghcr.io/tuist/}" '.[$ref] // empty
  | map({verificationResult: {statement: {subject: [{digest: {sha256: ltrimstr("sha256:")}}]}}})' "${dir}/attested.json"
`, { mode: 0o755 });
  const step = workflow(name).jobs.deploy.steps.find((s) => s.name === 'Verify sandbox image provenance');
  writeFileSync(join(dir, 'env'), '');
  // A deadline already passed: an unsigned image fails without the wait.
  const result = spawnSync('bash', ['-c', step.run.replace('SECONDS + 300', 'SECONDS')], {
    cwd: root,
    env: {
      ...env, PATH: `${dir}:${env.PATH}`, GITHUB_ENV: join(dir, 'env'), GITHUB_REPOSITORY: 'tuist/tuist',
      HELM_CHART_PATH: 'infra/helm/tuist', ENVIRONMENT: 'production', UNATTESTED_TAGS: '',
      SANDBOX_TEMPLATE_IMAGE_TAG: 'sha-aaaaaaaaaaaa', TEMPLATE_IMAGE_TAG: 'sha-aaaaaaaaaaaa', SANDBOXD_IMAGE_TAG: 'sha-bbbbbbbbbbbb',
      ...overrides,
    },
    encoding: 'utf8',
  });
  const exported = Object.fromEntries(readFileSync(join(dir, 'env'), 'utf8').trim().split('\n').filter(Boolean)
    .map((line) => [line.slice(0, line.indexOf('=')), line.slice(line.indexOf('=') + 1)]));
  return { ...result, exported, calls: () => readFileSync(join(dir, 'calls'), 'utf8') };
}

const attestedImages = {
  'tuist-sandbox-template:sha-aaaaaaaaaaaa': [digestOf('1')],
  'tuist-sandbox-template:sha-aaaaaaaaaaaa-ci': [digestOf('2')],
  'tuist-sandbox-template:sha-aaaaaaaaaaaa-provider': [digestOf('3')],
  'tuist-sandbox-template:sha-aaaaaaaaaaaa-claude-code-provider': [digestOf('4')],
  // Signed twice, as when a failed attest job is re-run.
  'tuist-sandbox-template:sha-aaaaaaaaaaaa-android': [digestOf('5'), digestOf('5')],
  'tuist-remote-execution:sha-aaaaaaaaaaaa': [digestOf('6')],
  'sandboxd:sha-bbbbbbbbbbbb': [digestOf('7')],
};

test('deploys hand on the digests whose provenance they verified', (t) => {
  const server = verifyImages(t, 'server-deployment.yml', attestedImages);
  assert.equal(server.status, 0, server.stdout + server.stderr);
  assert.deepEqual(JSON.parse(server.exported.SANDBOX_TEMPLATE_IMAGE_DIGESTS), {
    default: digestOf('1'), ci: digestOf('2'), provider: digestOf('3'), claudeCodeProvider: digestOf('4'), android: digestOf('5'),
  });
  assert.equal(server.exported.SANDBOXD_IMAGE_DIGEST, digestOf('7'));
  assert.match(server.calls(), /sandboxd-image\.yml --source-ref refs\/heads\/main/);
  const execution = verifyImages(t, 'remote-execution-deployment.yml', attestedImages);
  assert.equal(execution.status, 0, execution.stdout + execution.stderr);
  assert.deepEqual(execution.exported, {
    TEMPLATE_IMAGE_DIGEST: digestOf('1'), GATEWAY_IMAGE_DIGEST: digestOf('6'), SANDBOXD_IMAGE_DIGEST: digestOf('7'),
  });
});

test('deploys stop on an unsigned or ambiguous image in every environment', (t) => {
  for (const name of ['server-deployment.yml', 'remote-execution-deployment.yml']) {
    for (const environment of ['staging', 'canary', 'production']) {
      for (const sandboxd of [undefined, [digestOf('7'), digestOf('8')]]) {
        const result = verifyImages(t, name, { ...attestedImages, 'sandboxd:sha-bbbbbbbbbbbb': sandboxd }, { ENVIRONMENT: environment });
        assert.equal(result.status, 1, `${name} ${environment}`);
        assert.match(result.stdout, /::error::ghcr\.io\/tuist\/sandboxd:sha-bbbbbbbbbbbb/);
      }
    }
    // Allowed by hand: deploys, by tag.
    const allowed = verifyImages(t, name, { ...attestedImages, 'sandboxd:sha-bbbbbbbbbbbb': undefined }, { UNATTESTED_TAGS: 'sha-c sha-bbbbbbbbbbbb' });
    assert.equal(allowed.status, 0, allowed.stdout + allowed.stderr);
    assert.equal(allowed.exported.SANDBOXD_IMAGE_DIGEST, '');
  }
});

test('remote execution pulls the verified digests and still renders without them', () => {
  const chart = join(root, 'infra/helm/remote-execution');
  const upgrade = workflow('remote-execution-deployment.yml').jobs.deploy.steps.find((s) => s.name === 'helm upgrade --install').run;
  const sets = [...upgrade.matchAll(/--set (\S+)="\$(\w+)"/g)].map(([, key, variable]) => [key, variable]);
  const render = (values, environment = 'production') => {
    const result = spawnSync('helm', ['template', 'remote-execution', chart, '--namespace', 'tuist-sandboxes',
      '-f', `${chart}/values-managed-${environment}.yaml`, '-f', `${chart}/values-ci.yaml`,
      ...sets.flatMap(([key, variable]) => ['--set', `${key}=${values[variable] ?? ''}`])], { encoding: 'utf8' });
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.match(/image: "?ghcr\.io\/tuist\/[^"\s]+/g).map((image) => image.replace(/image: "?ghcr\.io\/tuist\//, ''));
  };
  const tags = { TEMPLATE_IMAGE_TAG: 'sha-aaaaaaaaaaaa', SANDBOXD_IMAGE_TAG: 'sha-bbbbbbbbbbbb' };
  const byTag = render(tags);
  // Only vmm, whose digest the values pin, has one without the deploy's.
  assert.ok(byTag.includes('sandboxd:sha-bbbbbbbbbbbb') && byTag.filter((image) => image.includes('@')).length === 1, byTag.join());
  const digests = { TEMPLATE_IMAGE_DIGEST: digestOf('1'), GATEWAY_IMAGE_DIGEST: digestOf('6'), SANDBOXD_IMAGE_DIGEST: digestOf('7') };
  for (const environment of ['staging', 'canary', 'production']) {
    const images = render({ ...tags, ...digests }, environment);
    assert.ok(images.every((image) => /@sha256:[0-9a-f]{64}$/.test(image)), images.join());
  }
  const pinned = render({ ...tags, ...digests });
  for (const image of [`tuist-sandbox-template:sha-aaaaaaaaaaaa@${digestOf('1')}`, `tuist-remote-execution:sha-aaaaaaaaaaaa@${digestOf('6')}`,
    `sandboxd:sha-bbbbbbbbbbbb@${digestOf('7')}`]) assert.ok(pinned.includes(image), image);
});

test('the template publisher exercises a new guest before pushing it', () => {
  const steps = workflow('sandbox-image.yml').jobs.build.steps;
  const check = steps.findIndex((s) => s.run?.includes('sandbox-image-check-guest.sh'));
  const push = steps.findIndex((s) => s.with?.push === true);
  assert.ok(check >= 0 && check < push);
  assert.equal(steps[check].if, "steps.existing.outputs.exists != 'true'");
});

test('the daemon publisher tags what its version script names', () => {
  const publisher = workflow('sandboxd-image.yml');
  const steps = publisher.jobs.build.steps;
  assert.match(publisher.jobs.version.steps.find((s) => s.id === 'version').run, /sandboxd-image-version\.sh/);
  assert.match(steps.find((s) => s.id === 'existing').run, /sandbox-image-exists\.sh/);
});

for (const environment of ['staging', 'canary', 'production', 'disabled']) {
  test(`deployment selects the template and daemon correctly in the ${environment} chart`, (t) => {
    const dir = fixture(t);
    const rendered = join(dir, 'render.yaml');
    const overlay = environment === 'disabled' ? 'staging' : environment;
    const chart = join(root, 'infra/helm/tuist');
    const args = ['template', 'custom', chart, '--namespace', `tuist-${overlay}`,
      '-f', `${chart}/values-managed-common.yaml`, '-f', `${chart}/values-managed-${overlay}.yaml`,
      '-f', `${chart}/values-ci.yaml`,
      // As the workflow's probe render: the DaemonSets ship in the
      // runner-nodes release, rendered from the same templates.
      '--set', 'runnerNodes.ownRelease=false'];
    if (environment === 'disabled') args.push('--set', 'sandboxes.enabled=false', '--set', 'ampOrbProvider.enabled=false');
    const initial = spawnSync('helm', args, { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 });
    assert.equal(initial.status, 0, initial.stderr);
    writeFileSync(rendered, initial.stdout);
    const deploy = workflow('server-deployment.yml').jobs.deploy;
    const shell = deploy.steps.find((s) => s.name === 'helm upgrade --install').run;
    // Execute the workflow's actual selector and tag helper against Helm output.
    const selector = shell.slice(shell.indexOf('sandbox_namespace='), shell.indexOf('rm -f "$registry_render"')).replaceAll('.kube-oidc/', '');
    assert.ok(selector.length > 0);
    const select = (overrides) => spawnSync('bash', ['-euc', 'add_set() { printf "%s=%s\\n" "$1" "$2"; }\nvmm_render_sets=()\n' + selector], {
      cwd: root,
      env: {
        ...env, registry_render: rendered, GITHUB_ENV: join(dir, 'github-env'), HELM_RELEASE_NAME: 'custom', NAMESPACE: `tuist-${overlay}`,
        SANDBOX_TEMPLATE_IMAGE_TAG: 'sha-abcdef012345', SANDBOXD_IMAGE_TAG: 'sha-0123456789ab', ...overrides,
      },
      encoding: 'utf8',
    });
    const selected = select({});
    assert.equal(selected.status, 0, selected.stderr);
    if (environment === 'disabled') {
      assert.equal(selected.stdout, '');
      return;
    }
    const sets = selected.stdout.trim().split('\n');
    assert.deepEqual(sets, ['sandboxes.templateImage.tag=sha-abcdef012345', 'sandboxes.image.tag=sha-0123456789ab']);
    const updated = spawnSync('helm', [...args, ...sets.flatMap((set) => ['--set-string', set]), '--show-only', 'templates/sandboxes.yaml'], {
      encoding: 'utf8',
    });
    assert.equal(updated.status, 0, updated.stderr);
    assert.match(updated.stdout, /image: "ghcr.io\/tuist\/tuist-sandbox-template:sha-abcdef012345"/);
    // Only the template installer pins the version (once per template it
    // installs); sandboxd follows the installer's current tag, so a template
    // upgrade does not roll it.
    const docs = updated.stdout.split(/^---$/m);
    const installer = docs.find((doc) => /kind: DaemonSet/.test(doc) && /name: custom-tuist-sandboxd-template$/m.test(doc));
    const daemon = docs.find((doc) => /kind: DaemonSet/.test(doc) && /name: custom-tuist-sandboxd$/m.test(doc));
    const pins = installer.match(/name: TEMPLATE_TAG\s+value: "[^"]*"/g) || [];
    assert.ok(pins.length >= 1);
    for (const pin of pins) assert.match(pin, /"sha-abcdef012345"$/);
    assert.doesNotMatch(daemon, /name: TEMPLATE_TAG\b/);
    assert.match(updated.stdout, /image: "ghcr.io\/tuist\/sandboxd:sha-0123456789ab"/);
    assert.doesNotMatch(updated.stdout, /template-digests/);

    // With the digests the provenance step verified, nodes pull those.
    const digests = { default: digestOf('1'), ci: digestOf('2'), provider: digestOf('3'), claudeCodeProvider: digestOf('4'), android: digestOf('5') };
    const pinned = select({ SANDBOX_TEMPLATE_IMAGE_DIGESTS: JSON.stringify(digests), SANDBOXD_IMAGE_DIGEST: digestOf('7') });
    assert.equal(pinned.status, 0, pinned.stderr);
    const pinnedSets = pinned.stdout.trim().split('\n');
    const render = spawnSync('helm', [...args, ...pinnedSets.flatMap((set) => ['--set', set])], { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 });
    assert.equal(render.status, 0, render.stderr);
    const template = 'ghcr.io/tuist/tuist-sandbox-template:sha-abcdef012345';
    assert.ok(render.stdout.includes(`image: "${template}@${digests.default}"`));
    assert.ok(!render.stdout.includes(`"${template}"`));
    assert.ok(render.stdout.includes(`image: "ghcr.io/tuist/sandboxd:sha-0123456789ab@${digestOf('7')}"`));
    // Every sandboxd image, vmm's included, whose digest the values pin.
    assert.doesNotMatch(render.stdout, /image: "ghcr\.io\/tuist\/sandboxd:[^"@]*"/);
    if (/TUIST_AMP_PROVIDER_IMAGE/.test(render.stdout)) {
      assert.ok(render.stdout.includes(`value: "${template}-provider@${digests.provider}"`));
      assert.ok(render.stdout.includes(`value: "${template}-claude-code-provider@${digests.claudeCodeProvider}"`));
    }
    // sandboxd learns the on-demand templates' digests from the ConfigMap,
    // outside config.env, whose hash restarts the daemons.
    const config = (output) => output.split(/^---$/m).find((doc) => /kind: ConfigMap/.test(doc) && /name: custom-tuist-sandboxd-config$/m.test(doc));
    assert.match(config(render.stdout), new RegExp(`template-digests: \\|\\s+sha-abcdef012345-ci ${digests.ci}\n`));
    assert.equal(config(render.stdout).includes(`sha-abcdef012345-android ${digests.android}`), environment !== 'canary');
    const loaded = (output) => config(output).match(/config\.env: \|\n((?: {4}.*\n|\s*\n)+)/)[1].trim();
    assert.equal(loaded(render.stdout), loaded(updated.stdout));

    // A server-only deploy names no sandbox tags: the live ones stay, with
    // the digests their own deploy pinned, and only those.
    writeFileSync(join(dir, 'kubectl'), `#!/bin/sh
case "$*" in
  *sandboxd-template*) echo "${template}@${digests.default}" ;;
  *sandboxd*) echo "ghcr.io/tuist/sandboxd:sha-0123456789ab$DAEMON_DIGEST" ;;
esac
`, { mode: 0o755 });
    writeFileSync(join(dir, 'helm'), `#!/bin/sh
[ "$1 $2" = "get values" ] && echo '${JSON.stringify({ sandboxes: {
    templateImage: { tag: 'sha-abcdef012345', digests } } })}'
`, { mode: 0o755 });
    for (const daemonDigest of ['', `@${digestOf('7')}`]) {
      const live = select({ PATH: `${dir}:${env.PATH}`, SANDBOX_TEMPLATE_IMAGE_TAG: '', SANDBOXD_IMAGE_TAG: '', DAEMON_DIGEST: daemonDigest });
      assert.equal(live.status, 0, live.stderr);
      assert.deepEqual(live.stdout.trim().split('\n'), pinnedSets.filter((set) => daemonDigest || !set.startsWith('sandboxes.image.digest=')));
    }
  });
}
