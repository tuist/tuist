---
{
  "title": "Docker",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "Use Docker on Tuist Runners: build and run containers, container jobs, service containers, private registries, and the image cache that keeps images between jobs."
}
---
# Docker {#docker}

Linux runners come with Docker ready to use. Each job gets its own Docker daemon inside the job's virtual machine, and the `docker` CLI, Buildx, and Compose are preinstalled. You don't need a setup action, and you don't need `sudo`.

```yaml
jobs:
  build:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - run: docker build -t my-app .
      - run: docker run --rm my-app ./run-checks.sh
```

> [!NOTE]
> **Linux only**
>
> macOS runners don't provide a Docker daemon. Use a Linux <.localized_link href="/guides/features/runners/profiles">profile</.localized_link> for jobs that need one.

## Running a job in a container {#running-a-job-in-a-container}

Point `container` at the image your job should run in. Tuist pulls it and runs every step inside it:

```yaml
jobs:
  test:
    runs-on: tuist-linux
    container:
      image: ghcr.io/my-org/android-ci:latest
      credentials:
        username: ${{ github.actor }}
        password: ${{ secrets.GITHUB_TOKEN }}
    steps:
      - uses: actions/checkout@v4
      - run: ./gradlew test
```

## Service containers {#service-containers}

`services` works the same way it does on GitHub-hosted runners. Services are reachable on `localhost` at their mapped ports:

```yaml
jobs:
  test:
    runs-on: tuist-linux
    services:
      postgres:
        image: postgres:16
        env:
          POSTGRES_PASSWORD: postgres
        ports:
          - 5432:5432
    steps:
      - uses: actions/checkout@v4
      - run: mix test
```

## Private registries {#private-registries}

Authenticate with the registry's own login action, or `docker login`, before pulling or pushing:

```yaml
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - run: docker pull ghcr.io/my-org/android-ci:latest
```

For a job-level `container`, pass the same credentials through the `credentials` key instead, as in the example above.

## Image cache {#image-cache}

On GitHub Actions, each repository keeps a Docker image cache between jobs. A
job starts with the images and build cache that the repository's earlier jobs
pulled and built, so job containers, service containers, `docker pull` and
`docker build` reuse layers instead of downloading or rebuilding them.

The cache attaches once a repository has a job that used Docker. That first job
starts empty, and the jobs after it get the cache. Fork pull requests never get
one.

### Which jobs save the cache {#which-jobs-save-the-cache}

Only successful push, schedule and manual-dispatch jobs on the repository's
default branch save their changes to the image cache. Every other job, including
pull request jobs and jobs on other branches, starts from the saved cache, but
its changes are discarded. This is narrower than for
<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">cache volumes</.localized_link>:
a job that saves the image cache controls the Docker daemon that writes it, so
only default-branch jobs are trusted to change what every later job runs.

If the runner profile limits which branches save and turns off **Default
branch**, no job saves the image cache. When two default-branch jobs finish
around the same time, their images are merged into the saved cache.

### What carries over {#what-carries-over}

Image layers and the build cache carry over; tags don't. At the end of each job,
Tuist removes the cached images' registry tags and all containers, volumes and
networks. A later job that uses an image still asks its registry what the tag
points to, with that job's credentials, and downloads only the layers it doesn't
already have. To use an image a previous job built, build it again: with the
cache, unchanged steps come from the build cache.

### Limits {#limits}

- Each repository's saved cache is kept to about **26 GB**, of which the build
  cache uses at most about **10 GB**. When it is fuller, the least recently used
  images go first.
- Images that no job pulled, ran or built for **14 days** are removed.
- A cache that no job used for **7 days** expires, and the next job starts
  empty.
- A job may start from a slightly older copy when a newer one hasn't reached its
  runner yet.

Image caches don't count toward billed cache storage. They appear as **Image
cache** under **Runners → Volumes**, where the **Images** tab lists what the cache
holds and administrators can delete it. To turn the cache off, edit the runner
profile under **Runners → Profiles** and turn off **Image cache**.

### Building images {#building-images}

Build with the default `docker` driver so builds use the image cache. Run
`docker build` directly, or use `docker/build-push-action` without
`docker/setup-buildx-action`, or with `driver: docker`:

```yaml
      - uses: docker/build-push-action@v6
        with:
          context: .
          tags: my-app:latest
```

The image lands in the job's image store, so it needs no `load: true`. Don't
set `cache-from: type=gha` or `cache-to: type=gha`: the `docker` driver doesn't
support them, and the image cache already keeps the layers.

`docker/setup-buildx-action` creates a `docker-container` builder by default.
That builder keeps its cache in a container with a new name for every job, so it
starts empty each time and doesn't use the image cache. Use it only when you
need what the `docker` driver lacks, such as multi-platform builds, and pair it
with a registry or `gha` cache.

For dependency downloads and compilers' caches inside a build, use BuildKit cache
mounts. Their contents survive in the build cache even when a step's input
changes, so changing one dependency doesn't download the rest again:

```dockerfile
# syntax=docker/dockerfile:1
FROM node:22
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY . .
RUN npm run build
```

Cache mounts count toward the 10 GB build cache limit.

## Image pulls {#image-pulls}

Docker Hub pulls are served through a pull-through cache that Tuist operates, so jobs don't consume Docker Hub's anonymous rate limit. Images from other registries are pulled directly.

For persistent dependency directories in native jobs or container jobs, see the <.localized_link href="/guides/features/runners/cache-volumes">cache volumes guide</.localized_link>.
