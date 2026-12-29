---
{
  "title": "Custom images",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "Run Linux runner jobs, sandboxes and agent sessions on your own image: register a public OCI image or a Dockerfile, build it, and select it on profiles and agent environments."
}
---
# Custom images {#custom-images}

A custom image replaces the <.localized_link href="/guides/features/runners/images">Tuist Linux image</.localized_link> with your own, so jobs and agent sessions start with your toolchains already installed instead of installing them on every run. One image serves three places:

- **Linux runner profiles.** Every job the profile runs boots the image.
- **Linux sandboxes.** A sandbox can boot the image instead of the default template.
- **Linux agent environments.** New sessions of a Claude, Claude Code or Gemini environment boot the image.

> [!NOTE]
> Custom images are in early access. [Contact us](mailto:contact@tuist.dev) to enable them for your account. Managing them requires an account administrator.

## Register an image {#register}

An image comes from one of two sources:

- **A public OCI image** on `docker.io` or `ghcr.io`, by tag or by SHA-256 digest, for example `ghcr.io/acme/ci:2026-12`. It must be pullable without credentials and built for `linux/amd64`. Tuist resolves a tag to the digest the registry serves when you register it, so the image doesn't change under you when the tag moves.
- **A Dockerfile** of up to 64 KiB. Tuist builds it in an isolated virtual machine and keeps the result in its own registry. The build has no context, so `COPY` and `ADD` can't read local files; fetch what you need with `RUN` instead.

### Requirements {#requirements}

Either way, the finished image needs what Tuist uses to run jobs and sessions:

- `bash`, `git`, `tar`, `sudo`, `runuser`, `umount`, `mkfs.ext4` and `resize2fs`
- a user and a group with the ID 1000
- an `/etc/sudoers` that includes `/etc/sudoers.d`, as distributions ship it

Minimal base images lack some of these. The stock `ubuntu:24.04` image has the user but not the tools, so this Dockerfile is a good start:

```dockerfile
FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y git sudo e2fsprogs
```

On a base image without a user 1000, add one with `RUN useradd --create-home --uid 1000 user`. When something is missing, the build fails and names it.

Register it from **Images** in your account's dashboard, or from the CLI:

```bash
tuist runner image register android-tools --source ghcr.io/acme/ci:2026-12
tuist runner image register web-tools --dockerfile ./Dockerfile
```

Registering doesn't pull or build anything. An account can have up to 20 images.

## Build it {#build}

Building turns the image into a disk that runners and sandboxes boot. For a Dockerfile, Tuist first builds the Dockerfile, reusing your account's build cache from earlier builds. Tuist then converts the image without running any of its code.

```bash
tuist runner image build <image-id>
```

A build usually takes a few minutes. The image's **Builds** tab lists its latest builds with their state and duration, and each build's **Log** tab streams the Dockerfile build's output while it runs and keeps it after it ends. From the CLI:

```bash
tuist runner image builds <image-id>
tuist runner image logs <image-id>   # the latest build
tuist runner image logs <image-id> --build <build-id>
```

A build fails when the Dockerfile fails, the source can't be pulled anonymously, the image lacks something from the <.localized_link href="/guides/features/runners/custom-images#requirements">requirements</.localized_link>, or it is larger than 8 GiB. The build's overview shows why.

## Use it {#use}

Select a converted image in these places:

- **On a Linux runner profile**, in the profile's **Image** field, or with `tuist runner profile update <profile> --image <image-id>`. Jobs that target the profile boot the image. `--clear-image` returns the profile to the Tuist image.
- **On a Linux agent environment**, in its row on the Claude or Gemini integration page, or with `tuist sandbox environment update <environment-id> --image <image-id>`. New sessions boot the image, while sessions that already have a sandbox keep theirs. `--clear-image` returns the environment to the default template. `tuist sandbox environment list` shows which image each environment boots.

The image's **Overview** tab shows how many runner jobs and sandboxes started from it over time, and how many profiles and environments use it.

## Update it {#update}

To change an image, update it rather than registering a new one. Profiles and environments keep pointing at it by name and ID:

```bash
tuist runner image update <image-id> --source ghcr.io/acme/ci:2026-12
tuist runner image update <image-id> --dockerfile ./Dockerfile
tuist runner image update <image-id>   # re-resolve the tag or rebuild
```

The image keeps running its current version while the update builds. Once the update converts, new jobs and sessions use it. If the update fails, nothing changes. The **Versions** tab, or `tuist runner image versions <image-id>`, lists the versions the image has run and marks the current one.

An image that never converted, for example because its first build failed, takes the new source in place. On the dashboard, use **Edit** on the image to change its Dockerfile and build again.

## Delete it {#delete}

Tuist refuses to delete an image that is building or that a runner profile or agent environment uses, and it names what uses the image. Clear the image from those first, then delete it from the dashboard or with `tuist runner image delete <image-id>`. Tuist erases what it built from a Dockerfile from its registry within a few hours.

## API and MCP {#api-and-mcp}

Everything above is also available through the [Tuist API](https://tuist.dev/api/docs) under `/api/accounts/{account_handle}/images`, and through the <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP server</.localized_link>'s account image tools. An image's `used_by` field lists the profiles and environments that select it. To clear the image on a profile or agent environment through the API, send an empty `account_image_id`.
