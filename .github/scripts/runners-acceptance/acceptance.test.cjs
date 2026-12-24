const assert = require('node:assert/strict');
const { execFileSync, spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const yaml = require('js-yaml');

const root = path.resolve(__dirname, '../../..');
const workflow = yaml.load(fs.readFileSync(path.join(root, '.github/workflows/runners-acceptance.yml'), 'utf8'));
const cascade = yaml.load(fs.readFileSync(path.join(root, '.github/workflows/server-production-deployment.yml'), 'utf8'));
const deployment = yaml.load(fs.readFileSync(path.join(root, '.github/workflows/server-deployment.yml'), 'utf8'));
const canaryStage = yaml.load(fs.readFileSync(path.join(root, '.github/workflows/server-canary-stage.yml'), 'utf8'));
const productionStage = yaml.load(fs.readFileSync(path.join(root, '.github/workflows/server-production-stage.yml'), 'utf8'));

test('native Linux ImageOS matches the actual Ubuntu release, not a fixed profile', () => {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'runner-image-os-'));
  try {
    const script = path.join(__dirname, 'linux-runtime.sh');
    // Run the image metadata assertions before the hardware-specific probes.
    const runtime = fs.readFileSync(script, 'utf8');
    const hardware = runtime.indexOf('test -c /dev/kvm');
    assert.ok(hardware > 0);
    const release = path.join(work, 'os-release');
    for (const [id, version, imageOS, valid] of [
      ['ubuntu', '22.04', 'ubuntu22', true],
      ['ubuntu', '24.04', 'ubuntu24', true],
      ['ubuntu', '22.04', 'ubuntu24', false],
      ['ubuntu', '24.04', 'ubuntu22', false],
      ['ubuntu', '24.04', '', false],
      ['debian', '24.04', 'ubuntu24', false],
    ]) {
      fs.writeFileSync(release, `ID=${id}\nVERSION_ID=${version}\n`);
      const result = spawnSync('bash', ['-c', `id() { echo 1001; }\n${runtime.slice(0, hardware).replace('/etc/os-release', release)}`, script], {
        encoding: 'utf8', env: { ...process.env, ImageOS: imageOS, GITHUB_STEP_SUMMARY: path.join(work, 'summary') },
      });
      assert.equal(result.status, valid ? 0 : 1, `${id} ${version}, ImageOS=${imageOS}: ${result.stdout}${result.stderr}`);
      if (!valid) assert.match(result.stdout, /::error title=Linux image\/runtime::/);
    }
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
});

test('Linux staging waits and fails closed in canary; other environments preserve background holds', () => {
  const deploy = deployment.jobs.deploy;
  const helm = deploy.steps.find(step => step.name === 'helm upgrade --install');
  assert.equal(deploy['timeout-minutes'], 150);
  assert.equal(helm['timeout-minutes'], 70);
  assert.match(helm.run, /if ! bash \.github\/scripts\/linux-runner-image-prepare\.sh "\$kvm_render" "\$HELM_RELEASE_NAME" "\$NAMESPACE"/);
  assert.match(helm.run, /::warning::Could not check Linux image staging/);
  assert.match(helm.run, /echo '\{"runnersFleetLinux":\{"imageHolds":\{\}\}\}' > "\$linux_staging_values"/);
  assert.match(helm.run, /helm_values_args\+=\(-f "\$linux_staging_values"\)/);
  assert.match(helm.run, /export LINUX_IMAGE_STAGING_WAIT_SECONDS=0\s+if \[ "\$TARGET_ENVIRONMENT" = "canary" \]; then\s+export LINUX_IMAGE_STAGING_WAIT_SECONDS=300/);
  assert.match(helm.run, /if ! bash \.github\/scripts\/linux-runner-image-prepare[^\n]+; then\s+if \[ "\$TARGET_ENVIRONMENT" = "canary" \]; then\s+echo '[^']+'\s+exit 1/);
});

for (const environment of ['canary', 'production']) {
  for (const failure of [false, true]) {
    test(`${environment} image preparation handles failure=${failure}`, () => {
      const work = fs.mkdtempSync(path.join(os.tmpdir(), 'image-prepare-caller-'));
      try {
        fs.mkdirSync(path.join(work, '.github/scripts'), { recursive: true });
        fs.writeFileSync(path.join(work, '.github/scripts/linux-runner-image-prepare.sh'),
          `echo "$LINUX_IMAGE_STAGING_WAIT_SECONDS" > "$TEST_MODE"\n${failure ? 'exit 1' : `echo '{"runnersFleetLinux":{"imageHolds":{}}}'`}\n`);
        const helm = deployment.jobs.deploy.steps.find(step => step.id === 'deploy-chart').run;
        const start = helm.indexOf('if [ -f .github/scripts/linux-runner-image-prepare.sh ]; then');
        const end = helm.indexOf('rm -f "$kvm_render"', start);
        assert.ok(start >= 0 && end > start);
        const result = spawnSync('bash', ['-c', `set -euo pipefail\nhelm_values_args=()\n${helm.slice(start, end)}\ncat "$linux_staging_values"`], {
          cwd: work, encoding: 'utf8', env: { ...process.env, TARGET_ENVIRONMENT: environment, TEST_MODE: path.join(work, 'mode'),
            TMPDIR: work, kvm_render: 'unused', HELM_RELEASE_NAME: 'tuist', NAMESPACE: 'canary' },
        });
        assert.equal(fs.readFileSync(path.join(work, 'mode'), 'utf8').trim(), environment === 'canary' ? '300' : '0');
        assert.equal(result.status !== 0, failure && environment === 'canary');
        if (failure && environment === 'canary') assert.match(result.stdout, /stopping before the Helm upgrade/);
        else assert.match(result.stdout, /"imageHolds":\{\}/);
      } finally {
        fs.rmSync(work, { recursive: true, force: true });
      }
    });
  }
}

// Production has no macOS probe while the alder one is paused; add 1 back with
// it. Its third probe is the account image's; canary has no such profile.
for (const [environment, label, count, dockerCache] of [['canary', 'tuist-canary-linux', 7, 'true'], ['canary', 'tuist-canary-linux', 4, 'false'], ['production', 'tuist-linux', 3, 'true']]) {
  test(`${environment} (Docker cache ${dockerCache}) plans native and container Linux probes in the watchdog count`, () => {
    const work = fs.mkdtempSync(path.join(os.tmpdir(), 'runner-plan-'));
    try {
      const output = path.join(work, 'output');
      execFileSync('bash', ['-c', workflow.jobs.plan.steps[0].run], {
        env: { ...process.env, ENVIRONMENT: environment, DOCKER_CACHE: dockerCache, GITHUB_OUTPUT: output },
      });
      const values = Object.fromEntries(fs.readFileSync(output, 'utf8').trim().split('\n').map(line => {
        const split = line.indexOf('=');
        return [line.slice(0, split), line.slice(split + 1)];
      }));
      assert.equal(JSON.parse(values.linux)[0].label, label);
      assert.equal(Number(values.probe_jobs), count);
      for (const [id, prefix] of [['linux', 'Linux native '], ['linux-container', 'Linux container ']]) {
        const job = workflow.jobs[id];
        assert.ok(job.name.startsWith(prefix));
        assert.deepEqual(job.needs, 'plan');
        assert.equal(job.strategy.matrix.target, '${{ fromJSON(needs.plan.outputs.linux) }}');
        assert.equal(job['runs-on'], '${{ matrix.target.label }}');
        assert.equal(job.if, undefined, 'required Linux coverage cannot silently skip');
        assert.notEqual(job['continue-on-error'], true);
      }
      assert.ok(workflow.jobs['linux-container'].container.image.startsWith('ubuntu:22.04@sha256:'));
      // The watchdog bounds and counts only jobs named `Linux ...`.
      const images = JSON.parse(values.linux_image);
      assert.equal(images.length, environment === 'production' ? 1 : 0);
      assert.ok(workflow.jobs['linux-image'].name.startsWith('Linux '));
      for (const target of images) assert.match(`Linux ${target.name} `, /^Linux account image /);
    } finally {
      fs.rmSync(work, { recursive: true, force: true });
    }
  });
}

test('production promotion requires canary runners acceptance', () => {
  // The gate runs inside the canary stage, which fails when it fails, and the
  // production stage runs only after the canary stage succeeded for this run.
  assert.equal(canaryStage.jobs['runners-acceptance'].needs, 'canary');
  assert.equal(canaryStage.jobs['runners-acceptance']['continue-on-error'], undefined);
  assert.equal(cascade.jobs.canary.uses, './.github/workflows/server-canary-stage.yml');
  assert.equal(cascade.jobs.production.uses, './.github/workflows/server-production-stage.yml');
  assert.ok(cascade.jobs.production.needs.includes('canary'));
  assert.match(cascade.jobs.production.if, /needs\.canary\.result == 'success'/);
  assert.match(cascade.jobs.production.if, /needs\.canary\.outputs\.deployed == 'true'/);
  assert.equal(productionStage.jobs.production.with.environment, 'production');
  const step = canaryStage.jobs['runners-acceptance'].steps.find(step => step.run?.includes('runners-acceptance/gate.sh'));
  assert.equal(step.env.ENVIRONMENT, 'canary');
});

const dockerPhases = ['cold', 'same-size-write', 'verify-final'];
const successfulJobs = [
  ...dockerPhases.map(phase => ({ name: `Linux Docker cache ${phase} / Build`, conclusion: 'success' })),
  { name: 'macOS rack (canary)', conclusion: 'success' },
  { name: 'macOS cache volumes (canary)', conclusion: 'success' },
  { name: 'Linux native default (canary)', conclusion: 'success' },
  { name: 'Linux container default (canary)', conclusion: 'success' },
].map((job, index) => ({ ...job, id: index + 1, status: 'completed', labels: ['canary'],
  created_at: '2026-01-01T00:00:00Z', started_at: '2026-01-01T00:00:01Z' }));

// `runs` lists the probe runs the gate dispatches after the first, as
// { jobs, conclusion, annotations }; annotations map a job id to the gate's
// filtered "level<TAB>title<TAB>message" lines.
function runScript(script, jobs, conclusion = 'success', env = {}, annotations = {}, runs = [], bin = '') {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'runner-gate-'));
  try {
    [{ jobs, conclusion, annotations }, ...runs].forEach((run, index) => {
      fs.writeFileSync(path.join(work, `jobs-${index + 1}.json`), JSON.stringify({ jobs: run.jobs }));
      fs.writeFileSync(path.join(work, `conclusion-${index + 1}`), run.conclusion);
      for (const [id, lines] of Object.entries(run.annotations ?? {})) {
        fs.writeFileSync(path.join(work, `annotations-${index + 1}-${id}`), `${lines}\n`);
      }
    });
    fs.writeFileSync(path.join(work, 'gh'), `#!/usr/bin/env bash
set -euo pipefail
run="$(cat "$TEST_WORK/run" 2>/dev/null || echo 1)"
case "$*" in
  'workflow run '*)
    echo "$*" >> "$TEST_WORK/dispatched"
    if [ -n "\${PRINT_RUN_URL:-}" ]; then
      n="$(wc -l < "$TEST_WORK/dispatched" | tr -d ' ')"
      echo "$n" > "$TEST_WORK/run"
      echo "https://github.com/tuist/tuist/actions/runs/$n"
    fi ;;
  'run list '*)
    [ -z "\${LIST_FAILS:-}" ] || exit 1
    wc -l < "$TEST_WORK/dispatched" | tr -d ' ' | tee "$TEST_WORK/run" ;;
  *'--jq .status') echo completed ;;
  *'--jq .conclusion') cat "$TEST_WORK/conclusion-$run" ;;
  'run cancel '*) touch "$TEST_WORK/cancelled" ;;
  *check-runs*)
    id="$(sed -E 's|.*check-runs/([0-9]+)/annotations.*|\\1|' <<< "$*")"
    cat "$TEST_WORK/annotations-$run-$id" 2>/dev/null || true ;;
  api*) cat "$TEST_WORK/jobs-$run.json" ;;
  *) echo "Unexpected gh call: $*" >&2; exit 1 ;;
esac
`, { mode: 0o755 });
    const result = spawnSync('bash', [path.join(__dirname, script)], {
      encoding: 'utf8', timeout: 5000,
      env: { ...process.env, PATH: `${work}:${bin ? `${bin}:` : ''}${process.env.PATH}`, TEST_WORK: work,
        GITHUB_REPOSITORY: 'tuist/tuist',
        GITHUB_RUN_ID: '42', GITHUB_RUN_ATTEMPT: '1', GITHUB_STEP_SUMMARY: path.join(work, 'summary'),
        DOCKER_CACHE_PROBES: 'true', ENVIRONMENT: 'canary', EXPECTED_LINUX_IMAGE: 'ghcr.io/tuist/tuist-linux-runner@sha256:' + 'a'.repeat(64), EXPECTED_PROBE_JOBS: '7', MACOS_PICKUP_MINUTES: '15', LINUX_PICKUP_MINUTES: '10',
        EXPECTED_MACOS_IMAGES: JSON.stringify(['ghcr.io/tuist/tuist-runner@sha256:' + 'c'.repeat(64)]), ...env },
    });
    assert.equal(result.error, undefined, result.error?.message);
    const dispatched = path.join(work, 'dispatched');
    return { ...result, cancelled: fs.existsSync(path.join(work, 'cancelled')),
      dispatches: fs.existsSync(dispatched) ? fs.readFileSync(dispatched, 'utf8').trim().split('\n').length : 0,
      dispatchedArgs: fs.existsSync(dispatched) ? fs.readFileSync(dispatched, 'utf8') : '' };
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

test('gate accepts a complete successful run', () => {
  assert.equal(runScript('gate.sh', successfulJobs).status, 0);
});
test('gate takes the run from the dispatch URL without listing runs', () => {
  const result = runScript('gate.sh', successfulJobs, 'success', { PRINT_RUN_URL: '1', LIST_FAILS: '1' });
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /actions\/runs\/1\b/);
});
for (const prefix of ['Linux native ', 'Linux container ', ...dockerPhases.map(phase => `Linux Docker cache ${phase} / Build`)]) {
  for (const state of ['missing', 'skipped', 'failure']) {
    test(`gate rejects ${state} ${prefix.trim()} even with a successful aggregate conclusion`, () => {
      const jobs = state === 'missing'
        ? successfulJobs.filter(job => !job.name.startsWith(prefix))
        : successfulJobs.map(job => job.name.startsWith(prefix) ? { ...job, conclusion: state } : job);
      const result = runScript('gate.sh', jobs);
      assert.notEqual(result.status, 0);
      assert.match(result.stdout, /Linux acceptance/);
    });
  }
}
for (const images of ['', '[]', '["ghcr.io/tuist/tuist-runner:macos-26-6-0.49.4"]']) {
  test(`canary gate requires the deployed macOS digests (${images || 'unset'})`, () => {
    const result = runScript('gate.sh', successfulJobs, 'success', { EXPECTED_MACOS_IMAGES: images });
    assert.notEqual(result.status, 0);
    assert.match(result.stdout, /macOS acceptance/);
  });
}
// Deploys that change no Docker cache path skip the chain; native and
// container Linux coverage stays required.
test('gate without the Docker cache chain dispatches it off and still requires Linux coverage', () => {
  const withoutDocker = successfulJobs.filter(job => !job.name.startsWith('Linux Docker cache '));
  const result = runScript('gate.sh', withoutDocker, 'success', { DOCKER_CACHE: 'false' });
  assert.equal(result.status, 0, result.stdout);
  assert.match(result.dispatchedArgs, /-f docker_cache=false/);
  const noNative = withoutDocker.filter(job => !job.name.startsWith('Linux native '));
  assert.notEqual(runScript('gate.sh', noNative, 'success', { DOCKER_CACHE: 'false' }).status, 0);
});
test('gate dispatches the Docker cache chain by default', () => {
  const result = runScript('gate.sh', successfulJobs);
  assert.match(result.dispatchedArgs, /-f docker_cache=true/);
});
test('the cascade runs the Docker cache chain only when its paths changed', () => {
  const gate = canaryStage.jobs['runners-acceptance'].steps.find(step => step.run?.endsWith('gate.sh'));
  assert.equal(gate.env.DOCKER_CACHE, '${{ inputs.docker_cache }}');
  assert.equal(cascade.jobs.canary.with.docker_cache, "${{ needs.check-releases.outputs.docker-cache-changed != 'false' }}");
  assert.equal(cascade.jobs['check-releases'].outputs['docker-cache-changed'], '${{ steps.deployable.outputs.docker-cache-changed }}');
});

test('gate preserves aggregate workflow failures', () => {
  assert.notEqual(runScript('gate.sh', successfulJobs, 'failure').status, 0);
});
// What the watchdog leaves when GitHub never delivers a probe job's queued
// webhook: the probe is cancelled with the run and only `Dispatch` failed.
const undispatchedJobs = [
  ...successfulJobs.map(job => job.name.startsWith('macOS ') ? { ...job, conclusion: 'cancelled' } : job),
  { id: 8, name: 'Dispatch watchdog', status: 'completed', conclusion: 'failure', labels: ['ubuntu-latest'] },
];
const dispatchAnnotation = { 8: 'failure\tDispatch\tmacOS rack (canary): no runner picked up runs-on canary within 15 minutes' };
test('gate dispatches the probe once more when only dispatch failed', () => {
  const result = runScript('gate.sh', undispatchedJobs, 'cancelled', {}, dispatchAnnotation,
    [{ jobs: successfulJobs, conclusion: 'success' }]);
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.equal(result.dispatches, 2);
  assert.match(result.stdout, /::warning title=Dispatch \(canary\)::/);
  assert.doesNotMatch(result.stdout, /::error/);
});
test('gate fails when the second probe run is not dispatched either', () => {
  const result = runScript('gate.sh', undispatchedJobs, 'cancelled', {}, dispatchAnnotation,
    [{ jobs: undispatchedJobs, conclusion: 'cancelled', annotations: dispatchAnnotation }]);
  assert.notEqual(result.status, 0);
  assert.equal(result.dispatches, 2);
  assert.match(result.stdout, /::error title=Dispatch \(canary\)::/);
});
test('gate does not retry dispatch when another layer also failed', () => {
  const jobs = undispatchedJobs.map(job => job.name.startsWith('Linux native ') ? { ...job, conclusion: 'failure' } : job);
  const result = runScript('gate.sh', jobs, 'failure', {},
    { ...dispatchAnnotation, 7: 'failure\tKura auth\tthe token was rejected' },
    [{ jobs: successfulJobs, conclusion: 'success' }]);
  assert.notEqual(result.status, 0);
  assert.equal(result.dispatches, 1);
  assert.match(result.stdout, /::error title=Kura auth \(canary\)::/);
});
test('watchdog accepts all seven started probes', () => {
  const result = runScript('dispatch-watchdog.sh', successfulJobs);
  assert.equal(result.status, 0);
  assert.equal(result.cancelled, false);
});
test('watchdog fails and cancels when only the Linux container probe never starts', () => {
  const jobs = successfulJobs.map(job => job.name.startsWith('Linux container ')
    ? { ...job, status: 'queued', conclusion: null, started_at: null } : job);
  const result = runScript('dispatch-watchdog.sh', jobs);
  assert.notEqual(result.status, 0);
  assert.equal(result.cancelled, true);
  assert.match(result.stdout, /Linux container/);
});

// Tuist's answer about the stuck job comes from a stand-in for curl. `sleep`
// ends the script, so SIGTERM means the watchdog chose to keep waiting.
function runLimitedWatchdog(waitedMinutes, answer) {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'watchdog-limit-'));
  try {
    fs.writeFileSync(path.join(work, 'sleep'), '#!/usr/bin/env bash\nkill -TERM "$PPID"\n', { mode: 0o755 });
    fs.writeFileSync(path.join(work, 'curl'), `#!/usr/bin/env bash
case "$*" in
  *oidc.example*) echo '{"value":"oidc"}' ;;
  *api/auth/oidc/token) cat > /dev/null; echo '{"access_token":"token"}' ;;
  *api/accounts/tuist/runners/jobs/6) echo '${answer}' ;;
  *) echo "Unexpected curl call: $*" >&2; exit 1 ;;
esac
`, { mode: 0o755 });
    const jobs = successfulJobs.map(job => job.id === 6 ? { ...job, status: 'queued', conclusion: null,
      started_at: null, created_at: new Date(Date.now() - waitedMinutes * 60000).toISOString().replace(/\.\d+Z/, 'Z') } : job);
    return runScript('dispatch-watchdog.sh', jobs, 'success', {
      TUIST_URL: 'https://tuist.example', LIMIT_WAIT_MINUTES: '45',
      ACTIONS_ID_TOKEN_REQUEST_URL: 'https://oidc.example?v=1', ACTIONS_ID_TOKEN_REQUEST_TOKEN: 'request',
    }, {}, [], work);
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

test('watchdog keeps waiting while the account is at its concurrency limit', () => {
  const result = runLimitedWatchdog(20, '{"waiting_for_concurrency_limit":true}');
  assert.equal(result.signal, 'SIGTERM', result.stdout + result.stderr);
  assert.equal(result.cancelled, false);
  assert.match(result.stdout, /waiting for the account's concurrency limit/);
  assert.doesNotMatch(result.stdout, /::error/);
});

test('watchdog reports a limit that never cleared as inconclusive', () => {
  const result = runLimitedWatchdog(46, '{"waiting_for_concurrency_limit":true}');
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.equal(result.cancelled, true);
  assert.match(result.stdout, /::warning title=Dispatch inconclusive::/);
});

for (const answer of ['{"waiting_for_concurrency_limit":false}', '{"message":"Runner job not found."}', '{"status":"queued"}', 'not json']) {
  test(`watchdog still fails a stuck job when Tuist answers ${answer}`, () => {
    const result = runLimitedWatchdog(20, answer);
    assert.equal(result.status, 1, result.stdout + result.stderr);
    assert.equal(result.cancelled, true);
    assert.match(result.stdout, /::error title=Dispatch::/);
  });
}

test('time to start leaves out a probe cancelled before it got a runner', () => {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'image-start-'));
  try {
    const job = { name: 'Linux account image (a)', created_at: '2026-01-01T00:00:00Z' };
    fs.writeFileSync(path.join(work, 'jobs.json'), JSON.stringify({ jobs: [
      { ...job, started_at: '2026-01-01T00:00:00Z', runner_id: 0, conclusion: 'cancelled' },
      { ...job, name: 'Linux account image (b)', started_at: '2026-01-01T00:00:10Z', runner_id: 7, conclusion: 'success' },
    ] }));
    fs.writeFileSync(path.join(work, 'gh'), `#!/usr/bin/env bash\ncat '${work}/jobs.json'\n`, { mode: 0o755 });
    const result = spawnSync('bash', ['-c', workflow.jobs['linux-image-start'].steps[0].run], {
      encoding: 'utf8', env: { ...process.env, PATH: `${work}:${process.env.PATH}`, GITHUB_REPOSITORY: 'tuist/tuist',
        GITHUB_RUN_ID: '1', GITHUB_RUN_ATTEMPT: '1', GITHUB_STEP_SUMMARY: path.join(work, 'summary'), WARN_SECONDS: '90' },
    });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, 'Linux account image (b): started 10s after it was queued\n');
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
});

test('Docker phases are sequential, canary-only, and use one immutable workflow revision', () => {
  let previous = 'plan';
  for (const phase of dockerPhases) {
    const job = workflow.jobs[`docker-${phase}`];
    assert.equal(job.name, `Linux Docker cache ${phase}`);
    assert.ok(job.needs.includes(previous));
    assert.equal(job.if, "inputs.environment == 'canary' && inputs.docker_cache != false");
    assert.equal(job.uses, './.github/workflows/runners-docker-cache-probe.yml');
    assert.equal(job.with.phase, phase);
    assert.equal(job.with.expected_linux_image, '${{ inputs.expected_linux_image }}');
    assert.notEqual(job['continue-on-error'], true);
    previous = `docker-${phase}`;
  }
  assert.equal(workflow.concurrency['cancel-in-progress'], false);
});

test('candidate digest flows from the intended deploy image through the gate', () => {
  assert.equal(deployment.on.workflow_call.outputs.linux_runner_image.value, '${{ jobs.deploy.outputs.linux_runner_image }}');
  assert.equal(deployment.jobs.deploy.outputs.linux_runner_image, '${{ steps.deploy-chart.outputs.linux_runner_image }}');
  const helm = deployment.jobs.deploy.steps.find(step => step.id === 'deploy-chart');
  assert.match(helm.run, /echo "linux_runner_image=ghcr.io\/tuist\/tuist-linux-runner@\$\{linux_runner_image_digest\}" >> "\$GITHUB_OUTPUT"/);
  const gate = canaryStage.jobs['runners-acceptance'].steps.find(step => step.run?.endsWith('gate.sh'));
  assert.equal(gate.env.EXPECTED_LINUX_IMAGE, '${{ needs.canary.outputs.linux_runner_image }}');
});

test('macOS digests flow from canary to the probe, which rejects any other image', () => {
  assert.equal(deployment.on.workflow_call.outputs.macos_runner_images.value, '${{ jobs.deploy.outputs.macos_runner_images }}');
  assert.equal(deployment.jobs.deploy.outputs.macos_runner_images, '${{ steps.macos-images.outputs.macos_runner_images }}');
  const gate = canaryStage.jobs['runners-acceptance'].steps.find(step => step.run?.endsWith('gate.sh'));
  assert.equal(gate.env.EXPECTED_MACOS_IMAGES, '${{ needs.canary.outputs.macos_runner_images }}');
  const step = workflow.jobs.macos.steps.find(step => step.name === 'Runner');
  assert.equal(step.env.EXPECTED_MACOS_IMAGES, '${{ inputs.expected_macos_images }}');
  const deployed = JSON.stringify(['candidate@sha256:new', 'candidate@sha256:stacked']);
  const run = (env) => spawnSync('bash', ['-c', step.run], { encoding: 'utf8', env: { ...process.env, ...env } });
  for (const image of ['candidate@sha256:old', '']) {
    const result = run({ EXPECTED_MACOS_IMAGES: deployed, TUIST_RUNNER_IMAGE: image });
    assert.notEqual(result.status, 0);
    assert.match(result.stdout, /Acceptance ran on/);
  }
  assert.equal(run({ EXPECTED_MACOS_IMAGES: deployed, TUIST_RUNNER_IMAGE: 'candidate@sha256:stacked' }).status, 0);
  // Scheduled production runs supply no expectation and only report the image.
  assert.equal(run({ EXPECTED_MACOS_IMAGES: '', TUIST_RUNNER_IMAGE: 'anything' }).status, 0);
});

test('canary waits for staged macOS images instead of holding; other environments hold once', () => {
  const step = deployment.jobs.deploy.steps.find(step => step.id === 'macos-images');
  const digests = JSON.stringify({ '26.6': 'sha256:' + 'a'.repeat(64) });
  const now = Math.floor(Date.now() / 1000);
  // Runs the step against a gate that prints each of `outputs` in turn.
  const runStep = (environment, outputs) => {
    const work = fs.mkdtempSync(path.join(os.tmpdir(), 'macos-staging-'));
    try {
      fs.mkdirSync(path.join(work, '.github/scripts'), { recursive: true });
      fs.mkdirSync(path.join(work, 'bin'));
      fs.writeFileSync(path.join(work, 'outputs'), outputs.map(output => JSON.stringify(output)).join('\n') + '\n');
      // Records the age allowance each call used.
      fs.writeFileSync(path.join(work, '.github/scripts/runner-image-staging-gate.sh'), `#!/usr/bin/env bash
echo "\${RUNNER_IMAGE_STAGING_TIMEOUT_SECONDS:-default}" >> calls
sed -n "$(wc -l < calls)p" outputs
`, { mode: 0o755 });
      fs.writeFileSync(path.join(work, 'bin/sleep'), `#!/usr/bin/env bash
[ "$TARGET_ENVIRONMENT" = canary ] || { echo 'production must not wait' >&2; exit 1; }
`, { mode: 0o755 });
      fs.writeFileSync(path.join(work, 'env'), '');
      fs.writeFileSync(path.join(work, 'output'), '');
      const result = spawnSync('bash', ['-e', '-c', step.run], { cwd: work, encoding: 'utf8', env: { ...process.env,
        PATH: `${path.join(work, 'bin')}:${process.env.PATH}`, TARGET_ENVIRONMENT: environment,
        RUNNER_IMAGE_DIGESTS: digests, GITHUB_ENV: path.join(work, 'env'), GITHUB_OUTPUT: path.join(work, 'output') } });
      const read = file => fs.readFileSync(path.join(work, file), 'utf8');
      return { result, calls: read('calls').trim().split('\n'), env: read('env'), output: read('output') };
    } finally {
      fs.rmSync(work, { recursive: true, force: true });
    }
  };
  const a = { '26.6': 'sha256:' + 'a'.repeat(64) };
  const b = { '26.6': 'sha256:' + 'b'.repeat(64) };
  const staging = { digests: b, stacked: {}, staging: { '26.6.standalone': now - 600 } };
  const staged = { digests: a, stacked: {}, staging: {} };

  // Canary waits while the hosts stage the release, then qualifies it.
  let run = runStep('canary', [staging, staging, staged]);
  assert.equal(run.result.status, 0, run.result.stderr);
  assert.equal(run.calls.length, 3);
  assert.ok(run.calls.every(call => Number(call) >= 86400), 'canary must not accept announcement age');
  assert.match(run.env, /RUNNER_IMAGE_DIGESTS=\{"26.6":"sha256:a+"\}/);
  assert.match(run.output, /^macos_runner_images=\["ghcr.io\/tuist\/tuist-runner@sha256:a{64}"\]$/m);

  // Production holds once, and acceptance expects the release's images.
  run = runStep('production', [staging]);
  assert.equal(run.result.status, 0, run.result.stderr);
  assert.deepEqual(run.calls, ['default']);
  assert.match(run.env, /RUNNER_IMAGE_DIGESTS=\{"26.6":"sha256:b+"\}/);
  assert.match(run.output, /^macos_runner_images=\["ghcr.io\/tuist\/tuist-runner@sha256:a{64}"\]$/m);

  // Canary gives up 90 minutes after the announcement, not after its own start.
  run = runStep('canary', [{ ...staging, staging: { '26.6.standalone': now - 5401 } }]);
  assert.notEqual(run.result.status, 0);
  assert.equal(run.calls.length, 1);
  assert.match(run.result.stdout, /within 90 minutes of their announcement/);

  // A line a newer release replaced keeps its image on canary, and
  // acceptance expects that image.
  run = runStep('canary', [{ digests: b, stacked: {}, staging: {} }]);
  assert.equal(run.result.status, 0, run.result.stderr);
  assert.match(run.env, /RUNNER_IMAGE_DIGESTS=\{"26.6":"sha256:b+"\}/);
  assert.match(run.output, /^macos_runner_images=\["ghcr.io\/tuist\/tuist-runner@sha256:b{64}"\]$/m);
});

test('publication windows cannot make the watchdog finish before cache probes appear', () => {
  const windows = dockerPhases.map(phase => ({ ...successfulJobs[0], name: `Linux Docker cache ${phase} / Publication window` }));
  // Including windows alongside a queued real probe must still fail dispatch.
  const jobs = [...successfulJobs.map(job => job.name === 'Linux Docker cache verify-final / Build'
    ? { ...job, status: 'queued', conclusion: null, started_at: null } : job), ...windows];
  const result = runScript('dispatch-watchdog.sh', jobs);
  assert.notEqual(result.status, 0);
  assert.equal(result.cancelled, true);
  assert.match(result.stdout, /verify-final/);
});

test('canary qualifies the acceptance pool before production enables Docker caching', () => {
  const values = file => yaml.load(fs.readFileSync(path.join(root, 'infra/helm/tuist', file), 'utf8'));
  const canary = values('values-managed-canary.yaml').runnersFleetLinux.cacheVolumes;
  assert.equal(canary.enabled, true);
  assert.equal(canary.dockerCache.enabled, true);
  assert.deepEqual(canary.dockerCache.pools, ['tuist-tuist-runner-pool-linux-2vcpu-8gb']);
  assert.equal(values('values-managed-production.yaml').runnersFleetLinux.cacheVolumes.dockerCache.enabled, true);
});

test('only the cold phase empties the build cache, before the builder is set up', () => {
  const probe = yaml.load(fs.readFileSync(path.join(root, '.github/workflows/runners-docker-cache-probe.yml'), 'utf8'));
  const steps = probe.jobs.build.steps;
  const reset = steps.findIndex(step => step.name === 'Start from an empty build cache');
  const builder = steps.findIndex(step => step.uses === './.github/actions/setup-docker-builder');
  assert.ok(reset >= 0 && reset < builder);
  assert.equal(steps[reset].if, "inputs.phase == 'cold'");
  assert.match(steps[reset].run, /docker builder prune -af/);
  assert.match(steps[reset].run, /--filter label=dev\.tuist\.cache=buildkit \| xargs -r docker volume rm/);
});

// The same-size write reads the `second` marker, which only the cold job's
// in-job seed build publishes now that the gate has no separate
// changed-source job. Without it every canary deploy would fail at that phase.
for (const [phase, expected] of [['cold', ['cold', 'seed']], ['same-size-write', ['same-size-write']], ['verify-final', ['verify-final']]]) {
  test(`${phase} probe runs the ${expected.join(' then ')} build for both drivers`, () => {
    const work = fs.mkdtempSync(path.join(os.tmpdir(), 'docker-phases-'));
    try {
      const probe = yaml.load(fs.readFileSync(path.join(root, '.github/workflows/runners-docker-cache-probe.yml'), 'utf8'));
      const step = probe.jobs.build.steps.find(step => step.name === 'Verify both drivers');
      fs.mkdirSync(path.join(work, '.github/scripts'), { recursive: true });
      fs.writeFileSync(path.join(work, '.github/scripts/docker-build-cache-benchmark.sh'),
        'echo "$CACHE_DRIVER $CACHE_PHASE $CACHE_BUILDER" >> "$RUNNER_TEMP/builds"; mkdir "$RUNNER_TEMP/docker-build-cache-results"\n');
      const result = spawnSync('bash', ['-c', step.run], {
        cwd: work, encoding: 'utf8',
        env: { ...process.env, CACHE_PHASE: phase, BUILDER: 'keyed', RUNNER_TEMP: work, GITHUB_RUN_ID: '1', GITHUB_RUN_ATTEMPT: '1' },
      });
      assert.equal(result.status, 0, result.stderr);
      const builds = fs.readFileSync(path.join(work, 'builds'), 'utf8').trim().split('\n');
      assert.deepEqual(builds, [
        ...expected.map(name => `docker ${name} default`),
        ...expected.map(name => `docker-container ${name} keyed`),
      ]);
    } finally {
      fs.rmSync(work, { recursive: true, force: true });
    }
  });
}

test('probe rejects an older candidate image before any build', () => {
  const probe = yaml.load(fs.readFileSync(path.join(root, '.github/workflows/runners-docker-cache-probe.yml'), 'utf8'));
  const check = probe.jobs.build.steps.find(step => step.name === 'Require candidate runner and mounted cache');
  const result = spawnSync('bash', ['-c', check.run], {
    encoding: 'utf8', env: { ...process.env, EXPECTED_LINUX_IMAGE: 'candidate@sha256:new', TUIST_RUNNER_IMAGE: 'candidate@sha256:old' },
  });
  assert.notEqual(result.status, 0);
  assert.match(result.stdout, /Acceptance ran on candidate@sha256:old, expected candidate@sha256:new/);
});

for (const [mounted, bundled] of [[true, false], [false, false], [true, true], [false, true]]) {
  test(`candidate probe requires a real mount: mounted=${mounted}, agent bundle=${bundled}`, () => {
    const work = fs.mkdtempSync(path.join(os.tmpdir(), 'docker-probe-'));
    try {
      const probe = yaml.load(fs.readFileSync(path.join(root, '.github/workflows/runners-docker-cache-probe.yml'), 'utf8'));
      const check = probe.jobs.build.steps.find(step => step.name === 'Require candidate runner and mounted cache');
      const stateDir = bundled ? path.join(work, 'state') : work;
      fs.mkdirSync(stateDir, { recursive: true });
      fs.writeFileSync(path.join(stateDir, '.tuist-docker.json'), JSON.stringify({ mounted, reason: 'denied', token: 'must-not-log' }));
      const result = spawnSync('bash', ['-c', check.run.replaceAll('/home/runner', bundled ? '/nonexistent' : work)], {
        encoding: 'utf8', env: { ...process.env, EXPECTED_LINUX_IMAGE: 'candidate', TUIST_RUNNER_IMAGE: 'candidate', TUIST_AGENT_ROOT: bundled ? work : '', GITHUB_STEP_SUMMARY: path.join(work, 'summary') },
      });
      assert.equal(result.status === 0, mounted);
      if (!mounted) {
        assert.match(result.stdout, /Docker cache is not mounted/);
        assert.match(result.stdout, /denied/);
      }
      assert.doesNotMatch(result.stdout, /must-not-log/);
    } finally {
      fs.rmSync(work, { recursive: true, force: true });
    }
  });
}
