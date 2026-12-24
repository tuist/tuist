defmodule Tuist.Sandboxes.Schemas do
  @moduledoc "Shared HTTP and MCP contracts for the public sandbox surface (`Tuist.Sandboxes.Query`)."
  alias OpenApiSpex.Schema
  alias Tuist.Sandboxes.Devices
  alias Tuist.Sandboxes.Egress
  alias Tuist.Sandboxes.Sandbox

  @statuses ["active", "idle", "starting", "resuming", "paused", "archived", "failed"]
  @sorts ["created", "last_active", "identifier"]
  @device_actions [
    :devices,
    :create_device,
    :boot_device,
    :launch_app,
    :open_url,
    :device_input,
    :device_ui,
    :screenshot,
    :delete_device
  ]

  def statuses, do: @statuses
  def sorts, do: @sorts

  def exposed_port do
    "SandboxExposedPort"
    |> object(%{
      id: uuid(),
      port: %Schema{type: :integer, minimum: 1, maximum: 65_535},
      url: %Schema{type: :string},
      visibility: %Schema{
        type: :string,
        enum: ["members", "public"],
        description:
          "members: viewers sign in with guest access to this sandbox, or present `access_token`. public: anyone with the URL."
      },
      access_token: %Schema{
        type: :string,
        description:
          "Admits a program to a members URL as the `X-Tuist-Port-Token` header or `tuist_port_token` query parameter, while the caller who received it keeps access to the sandbox. A secret; `rotate_token` revokes every one."
      },
      access_url: %Schema{type: :string, description: "`url` with `access_token` as its query parameter."},
      wake: %Schema{
        type: :boolean,
        description:
          "Present and true when a request resumes the persistent sandbox while it sleeps, instead of being refused."
      },
      cross_origin: %Schema{
        type: :boolean,
        description: "Present and true when the URL serves requests from other origins while the exposure is public."
      }
    })
    |> optional([:wake, :cross_origin])
  end

  # Fields only some responses carry, such as ones released CLIs, which
  # reject keys they don't know, never see.
  defp optional(%Schema{required: required} = schema, keys), do: %{schema | required: required -- keys}

  def wake_input,
    do: %Schema{
      type: :boolean,
      description:
        "Persistent sandboxes only: resume the sandbox when a request reaches the URL while it sleeps, instead of refusing it, so a client that reconnects, such as T3 Code, wakes it. Omitted keeps the current setting; new exposures don't wake. With `visibility: public`, anyone with the URL can wake the sandbox and bill its compute."
    }

  def cross_origin_input,
    do: %Schema{
      type: :boolean,
      description:
        "Serve requests from other origins, such as a desktop app's window like T3 Code's, while the exposure is public. They carry no Tuist credential, and the application's own CORS headers decide what the other origin can read. Omitted keeps the current setting; new exposures refuse other origins, and `visibility: members` with it is refused."
    }

  def background_input,
    do: %Schema{
      type: :boolean,
      description:
        "Persistent sandboxes only: run a long-lived process, such as a server, without keeping the sandbox awake. It has no timeout and gets no Tuist credential; the sandbox still sleeps when idle, and the process resumes with it. Its status updates when it is read. Leave out the timeout."
    }

  def prebuild(logs? \\ false) do
    text = %Schema{type: :string, nullable: true}
    date = %Schema{type: :string, format: "date-time", nullable: true}

    fields = %{
      id: %Schema{type: :string, format: "uuid"},
      account_id: integer(),
      agent_environment_id: %Schema{type: :integer, nullable: true},
      environment_name: text,
      repository: text,
      setup_sha256: text,
      platform: text,
      template: text,
      template_tag: text,
      vcpus: integer(),
      state: %Schema{type: :string, description: "building, ready, failed or cancelled"},
      snapshot_id: text,
      started_at: date,
      finished_at: date,
      error_message: text,
      logs_available: boolean(),
      logs_complete: boolean(),
      logs_truncated: boolean(),
      inserted_at: timestamp(),
      updated_at: timestamp()
    }

    fields = if logs?, do: Map.merge(fields, %{stdout: text, stderr: text}), else: fields
    object(if(logs?, do: "PrebuildDetails", else: "Prebuild"), fields)
  end

  def settings do
    %{
      object("SandboxSettings", %{
        member_limit_enabled: %{
          boolean()
          | description:
              "Whether each member may run at most `running_sandboxes_per_member` sandboxes at once. Off, members are bound only by the account's own limits."
        },
        running_sandboxes_per_member: %Schema{
          type: :integer,
          nullable: true,
          description:
            "How many sandboxes, Linux and macOS together, each member may run at once while the limit is on. Paused and archived sandboxes do not count. A sandbox counts against the member who created it; one created with an account token or by a Claude Code session counts only against the account."
        },
        creator_only_access: %{
          boolean()
          | description:
              "Whether only a sandbox's creator can run commands in it, reach its files and ports or use its devices. Members and administrators still list, pause, resume and delete every sandbox. A sandbox an account token created is reached only through that token; one created by an Amp Orb or a Claude Code session by nobody."
        }
      })
      | description: "The account's sandbox settings.",
        # Optional, so clients that know it still read servers that predate it.
        required: ["member_limit_enabled", "running_sandboxes_per_member"]
    }
  end

  def sandbox do
    %Schema{
      title: "Sandbox",
      description: "A persistent Linux or macOS sandbox VM.",
      type: :object,
      properties: %{
        id: %Schema{type: :string, format: "uuid"},
        state: %Schema{type: :string, enum: Enum.map(Sandbox.states(), &Atom.to_string/1)},
        status: %Schema{
          type: :string,
          description:
            "The status the dashboard shows: `active` while a worker or command runs, `idle` when running without one, `starting` while it boots, `failed` for the `error` state, otherwise the state (`resuming`, `paused`, `archived`). More values may be added."
        },
        platform: %Schema{type: :string, enum: ["linux", "darwin"], default: "linux"},
        resident: %Schema{type: :boolean, description: "Whether a macOS sandbox retains its process and capacity."},
        template: %Schema{type: :string},
        template_tag: %Schema{type: :string, nullable: true},
        vcpus: %Schema{
          type: :integer,
          description:
            "The vCPUs the VM has. A Linux sandbox has 16 and bursts into them when its node has idle cores; it is guaranteed `guaranteed_vcpus` and billed for the largest of that, the CPU it uses and a quarter vCPU per GiB of its memory. A macOS sandbox holds every vCPU."
        },
        memory_mb: %Schema{type: :integer},
        workspace_gb: %Schema{type: :integer},
        guaranteed_vcpus: %Schema{
          type: :number,
          description:
            "The vCPUs the sandbox is guaranteed while it runs: a quarter vCPU per GiB of memory, or what its creator picked if more, for a Linux sandbox; every vCPU for a macOS one."
        },
        node_name: %Schema{type: :string, nullable: true},
        hostname: %Schema{type: :string, nullable: true},
        agent_environment_id: %Schema{type: :integer, nullable: true},
        amp_orb_id: %Schema{type: :string, nullable: true},
        anthropic_session_id: %Schema{type: :string, nullable: true},
        residency_work_id: %Schema{type: :string, nullable: true},
        last_active_at: %Schema{type: :string, format: "date-time", nullable: true},
        paused_at: %Schema{type: :string, format: "date-time", nullable: true},
        archived_at: %Schema{
          type: :string,
          format: "date-time",
          nullable: true,
          description: "When the paused sandbox's disks were moved to object storage. Set while `state` is `archived`."
        },
        archive_bytes: %Schema{type: :integer, nullable: true, description: "Size of the stored archive in bytes."},
        lifetime_seconds: %Schema{
          type: :integer,
          nullable: true,
          description:
            "How long the sandbox may run after each create, resume or extension. Null for persistent sandboxes and for sandboxes an integration (an Amp Orb, a Claude session) owns, which never expire."
        },
        persistent: %Schema{
          type: :boolean,
          description:
            "Whether the sandbox is persistent: it has no lifetime, sleeps (pauses, then moves to object storage) when idle, wakes on the next command, and is never deleted for inactivity unless it has a `retention_days`. Its stored archive is billed while it sleeps."
        },
        retention_days: %Schema{
          type: :integer,
          nullable: true,
          description:
            "For a persistent sandbox, the days it may sleep before it is deleted. Null keeps it until it is deleted."
        },
        expires_at: %Schema{
          type: :string,
          format: "date-time",
          nullable: true,
          description:
            "When the sandbox's lifetime ends: its running commands are then cancelled and it is paused and archived, keeping its files; resuming it starts a new lifetime. Extend it before a command that may outlast it."
        },
        name: %Schema{
          type: :string,
          nullable: true,
          description:
            "The name its creator gave it, or a generated one such as `brisk-otter`, unique among the account's sandboxes until it is deleted."
        },
        created_by_me: %Schema{
          type: :boolean,
          description:
            "Whether the caller created the sandbox: the same user, or the same account token when no user did. False when it names no creator. Returned by create, get and list only. Names are unique per account, not per member, so check this before putting credentials in a sandbox found by its name."
        },
        labels: %{labels() | description: "The labels its creator gave it. Empty when it has none."},
        egress: %{
          egress()
          | nullable: true,
            description:
              "What its guest may reach besides Tuist; null when it reaches the internet. See `egress` on create."
        },
        egress_policy_id: %Schema{
          type: :string,
          format: "uuid",
          nullable: true,
          description:
            "The named egress policy (`GET .../sandboxes/egress-policies`) its `egress` was copied from; null for a policy of its own, or once that policy is deleted. Editing the policy changes only sandboxes created afterwards."
        },
        error_message: %Schema{type: :string, nullable: true},
        inserted_at: %Schema{type: :string, format: "date-time"},
        updated_at: %Schema{type: :string, format: "date-time"}
      },
      required: [:id, :state, :template, :vcpus, :memory_mb, :workspace_gb, :inserted_at, :updated_at]
    }
  end

  @doc "The shape a sandbox or agent environment is created with; every field is optional."
  def shape do
    %{
      platform: %Schema{
        type: :string,
        enum: ["linux", "darwin"],
        description: "Omitted: `darwin` when `xcode_version` is set, otherwise `linux`."
      },
      template: %Schema{type: :string, pattern: "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", description: "Sandbox template name."},
      xcode_version: %Schema{
        type: :string,
        nullable: true,
        description:
          "macOS only: the exact Xcode version the sandbox boots, such as `26.1.1`, one of those the server's macOS sandboxes serve. Pass the Xcode the repository builds with: another one, even another patch release, misses its caches and ready snapshot. Implies `platform: darwin`. Omitted, macOS sandboxes boot the default Xcode. A sandbox keeps its Xcode for life."
      },
      vcpus: %Schema{
        type: :integer,
        enum: [2, 4, 8],
        description:
          "With `memory_mb`, the shape. Linux: 2x4096, 4x8192 or 8x16384; the shape picks the memory, and every Linux sandbox boots with 16 vCPUs it bursts into. macOS: 8x8192, 8x16384 or 8x24576."
      },
      memory_mb: %Schema{type: :integer, enum: [4096, 8192, 16_384, 24_576]},
      workspace_gb: %Schema{type: :integer, minimum: 1, maximum: 100}
    }
  end

  @doc """
  What a sandbox is created with: its shape, its lifetime, on Linux the CPU it
  is guaranteed and, on macOS, the repository it boots ready for.
  """
  def create do
    choices = Enum.map(Sandbox.guaranteed_cpu_choices(), &Sandbox.vcpus/1)

    shape()
    |> Map.put(:lifetime_seconds, lifetime())
    |> Map.put(:persistent, %Schema{
      type: :boolean,
      default: false,
      description:
        "Linux only: create a persistent sandbox instead of one with a lifetime, so leave out `lifetime_seconds`. It runs until it is idle (no command, exec or SSH session), then sleeps: it pauses, and after a few hours paused its files, and its memory when it can, move to object storage. Any command or resume wakes it, in about 15 to 45 seconds from storage. It is never deleted for inactivity, only by a delete. It is billed for its CPU and memory while it runs, like any sandbox, and for its stored archive, per GiB-month, while it sleeps."
    })
    |> Map.put(:retention_days, %Schema{
      type: :integer,
      minimum: 1,
      maximum: Sandbox.max_retention_days(),
      description:
        "With `persistent: true` only: delete the sandbox once it has slept this many days without waking, counted from each sleep. Leave it out to keep the sandbox until it is deleted."
    })
    |> Map.put(:name, %{
      name()
      | description:
          "A name to find the sandbox by: #{Sandbox.max_name_length()} characters at most, letters, digits, `.`, `_` and `-`, starting with a letter or digit. It is unique among the account's sandboxes until that sandbox is deleted: a create with a name another sandbox holds answers 409 `name_taken` with that sandbox's id. Without one, the sandbox gets a generated name such as `brisk-otter`. List with `name` to find it. A sandbox keeps its name for life."
    })
    |> Map.put(:labels, %{
      labels()
      | description:
          "Labels to filter the account's sandboxes by, such as `{\"thread\": \"...\"}`: at most #{Sandbox.max_labels()} keys of letters, digits, `.`, `_`, `/` and `-` (#{Sandbox.max_label_key_length()} characters at most, starting and ending with a letter or digit) to strings of at most #{Sandbox.max_label_value_length()} characters. A sandbox keeps its labels for life."
    })
    |> Map.put(:guaranteed_vcpus, %Schema{
      type: :number,
      minimum: List.first(choices),
      maximum: List.last(choices),
      description:
        "Linux only: the vCPUs the sandbox is guaranteed while it runs, whatever the rest of its node does: #{Enum.join(choices, ", ")}. It is guaranteed a quarter vCPU per GiB of memory without one, and the larger of the two with one. It bursts into idle cores past its guarantee up to its 16 vCPUs, and is billed for at least its guarantee. A sandbox keeps its guarantee for life."
    })
    |> Map.put(:os_version, os_version())
    |> Map.put(:egress, %{
      egress()
      | nullable: true,
        description:
          "Linux only: limits what the sandbox's guest reaches over the network to `cidrs` (IPv4 addresses or CIDRs) and `domains` (exact names, or `*.example.com` for it and its subdomains, resolved through the node's DNS filter, which answers no other name). `{}` turns the internet off, and `mode: observe` only logs what it would refuse. At most #{Egress.max_entries()} entries together. Leave it out to use `egress_policy`, or, without either, the account's default policy (`GET .../sandboxes/egress-policies`), or the internet when it has none; `null` asks for the internet. Whatever the policy, its commands reach the Tuist URL and the account's cache, and port URLs and SSH keep working, since they reach the sandbox through its host. Change it later with `PUT .../egress`; sandboxes created from its snapshots take it."
    })
    |> Map.put(:egress_policy, %Schema{
      type: :string,
      description:
        "Linux only: one of the account's named egress policies (`GET .../sandboxes/egress-policies`), by name or ID, instead of `egress`. The sandbox copies the policy's rules, so editing the policy later changes only sandboxes created afterwards."
    })
    |> Map.put(:snapshot_id, %Schema{
      type: :string,
      format: "uuid",
      description:
        "Boots the sandbox from one of the account's snapshots (`POST .../sandboxes/:sandbox_id/snapshots`) instead of the template: it runs the snapshot's platform, image and workspace with the files the snapshot holds, so leave out `platform`, `template`, `xcode_version`, `os_version`, `workspace_gb`, `repository`, `egress` and `egress_policy`: it also takes the snapshot's egress policy, as the named policy it came from reads now when there is one. Its processes start afresh. The snapshot must be `ready`, and the caller must be able to reach inside the sandbox it was taken of: its creator, when the account limits sandboxes to their creator, and otherwise anyone whose cache access covers what that sandbox's commands could hold."
    })
    |> Map.put(:repository, %Schema{
      type: :string,
      minLength: 3,
      maxLength: 500,
      description:
        "The repository the sandbox is for: a github.com `owner/name` connected to one of the account's projects, or a GitLab project as `<host>/<path>` (such as `gitlab.com/group/app`) that the API token of the account's GitLab connection for that instance reads. A clone URL of either works too. A Linux sandbox boots from the repository's ready `[sandbox.linux]` prebuild, with the checkout in `/workspace/amp/repo`, and records the repository only then; without one it boots bare and a prebuild is started for the next sandbox. On macOS, when the `tuist.toml` at the root of the repository's default branch has a `[sandbox.macos]` setup, or else a Linux Claude Code environment of the account has a macOS setup script, the sandbox boots from that repository's snapshot for its Xcode and macOS, with the default branch cloned to `$HOME/work/<name>`, the prebuild script run and the project built there, so the first `tuist sandbox sync` sends only what changed. Without a snapshot it boots bare and one is built for the next sandbox; with a committed setup, the sandbox then clones and runs the prebuild itself before its first command. Its committed `boot` script runs before its first command after every cold boot. A repository nothing prepares boots bare. When that table pins `xcode` or `os`, a sandbox created without `xcode_version`, `os_version` and `template` boots the pinned pair."
    })
  end

  @doc "A user snapshot of a sandbox's disks (`Query.snapshot/1`)."
  def snapshot do
    object("SandboxSnapshot", %{
      id: uuid(),
      name: %Schema{type: :string, nullable: true},
      sandbox_id: %Schema{
        type: :string,
        format: "uuid",
        nullable: true,
        description: "The sandbox it was taken of; null once that sandbox is deleted."
      },
      platform: %Schema{type: :string, enum: ["linux", "darwin"]},
      template: %Schema{type: :string, description: "The image its sandboxes run."},
      workspace_gb: integer(),
      egress: %{
        egress()
        | nullable: true,
          description: "The egress policy of the sandbox it was taken of, which its sandboxes take; null for open."
      },
      egress_policy_id: %Schema{
        type: :string,
        format: "uuid",
        nullable: true,
        description:
          "The named egress policy that sandbox followed. Sandboxes created from the snapshot take that policy's rules as they are then, or `egress` once the policy is deleted."
      },
      status: %Schema{
        type: :string,
        description:
          "`saving` until its upload to storage completes, then `ready`, when any host can create sandboxes from it. A create during `saving` can only use the host that saved it."
      },
      size_bytes: %Schema{
        type: :integer,
        nullable: true,
        description: "What it stores: the archive's size once uploaded, else what its host measured; null until known."
      },
      memory: %Schema{
        type: :boolean,
        description:
          "Whether it keeps the sandbox's memory: a sandbox created from it on the host that saved it resumes the sandbox's running processes instead of booting its disks."
      },
      created_at: timestamp(),
      expires_at: %Schema{type: :string, format: "date-time", description: "When it is deleted."}
    })
  end

  @doc "The macOS release a macOS sandbox or prebuild runs, next to its Xcode."
  def os_version do
    %Schema{
      type: :string,
      nullable: true,
      pattern: "^macos-[0-9]+$",
      description:
        "macOS only: the macOS release the sandbox runs, such as `macos-27`, as runner profiles name it. An Xcode can be served on more than one release, so this picks the image next to `xcode_version`; a pair the server does not serve is refused with the served ones. Implies `platform: darwin`. Omitted, the sandbox runs the default release, as a runner profile does, when that serves the Xcode, else `macos-26`. A sandbox keeps its macOS for life."
    }
  end

  defp policy_ref, do: %Schema{type: :string, minLength: 1, description: "The egress policy's name or ID."}

  defp name,
    do: %Schema{
      type: :string,
      minLength: 1,
      maxLength: Sandbox.max_name_length(),
      pattern: "^[A-Za-z0-9][A-Za-z0-9._-]*$"
    }

  defp egress,
    do: %Schema{
      type: :object,
      properties: %{
        cidrs: %Schema{
          type: :array,
          items: %Schema{type: :string},
          description: "IPv4 addresses or CIDRs, such as `203.0.113.0/24`."
        },
        domains: %Schema{
          type: :array,
          items: %Schema{type: :string},
          description: "Names such as `api.github.com`, or `*.githubusercontent.com` for a domain's subdomains."
        },
        mode: %Schema{
          type: :string,
          enum: ["enforce", "observe"],
          description:
            "`enforce` (the default) refuses everything else. `observe` lets everything through and logs what `enforce` would refuse, so you can build the list from what the sandbox really reaches (`GET .../egress/log`)."
        }
      },
      required: [],
      additionalProperties: false
    }

  @doc "A named egress policy of the account (`Query.egress_policy/1`)."
  def egress_policy do
    object("SandboxEgressPolicy", %{
      id: uuid(),
      name: %Schema{type: :string, description: "Its name, unique in the account, such as `ci-github`."},
      egress: %{egress() | description: "Its rules, which sandboxes created with it copy."},
      default: %Schema{
        type: :boolean,
        description:
          "Whether new Linux sandboxes, those of agent sessions and Amp orbs included, get it when nothing names another policy or `egress`. At most one per account."
      },
      created_at: timestamp(),
      updated_at: timestamp()
    })
  end

  defp egress_record do
    nullable = fn schema -> %{schema | nullable: true} end

    object("SandboxEgressRecord", %{
      kind: %Schema{
        type: :string,
        enum: ["dns", "connection"],
        description: "`dns` counts lookups of `host`; `connection` counts new connections to `addr`:`port`."
      },
      host:
        nullable.(%Schema{
          type: :string,
          description: "The name looked up, or for a connection the name the sandbox last resolved `addr` from."
        }),
      addr: nullable.(%Schema{type: :string, description: "The IPv4 address a connection went to."}),
      port: nullable.(%Schema{type: :integer}),
      protocol: nullable.(%Schema{type: :string, description: "`tcp`, `udp` or `icmp`."}),
      verdict: %Schema{
        type: :string,
        enum: ["allowed", "denied", "observed"],
        description: "`observed` is traffic the policy refuses that observe mode let through."
      },
      count: %Schema{
        type: :integer,
        description: "Lookups, or new connections, at most 20 a second per verdict."
      },
      first_seen: timestamp(),
      last_seen: timestamp(),
      account_first_seen: %{
        timestamp()
        | description:
            "When any sandbox of the account first reached this record's destination (`host`, else `addr`), as far back as the 30-day log goes."
      },
      new:
        nullable.(%Schema{
          type: :boolean,
          description:
            "Whether no sandbox in the account had reached the destination before this sandbox was created. Null until the account's log goes back 7 days before the sandbox's creation."
        })
    })
  end

  defp labels,
    do: %Schema{
      type: :object,
      maxProperties: Sandbox.max_labels(),
      additionalProperties: %Schema{type: :string, maxLength: Sandbox.max_label_value_length()}
    }

  @doc "A sandbox lifetime in seconds, for create and extend."
  def lifetime do
    %Schema{
      type: :integer,
      minimum: 300,
      maximum: Sandbox.max_lifetime_seconds(),
      description:
        "How long the sandbox may run, in seconds, from now and again after each resume: #{div(Sandbox.default_lifetime_seconds(), 3600)} hours by default, at most #{div(Sandbox.max_lifetime_seconds(), 3600)}. When it ends, running commands are cancelled and the sandbox is paused and archived, keeping its files, so a forgotten sandbox stops billing and frees its Mac."
    }
  end

  def pagination do
    object("SandboxPagination", %{
      current_page: integer(),
      page_size: integer(),
      total_count: integer(),
      total_pages: integer(),
      has_next_page: %Schema{type: :boolean},
      has_previous_page: %Schema{type: :boolean}
    })
  end

  def response(:list), do: object("Sandboxes", %{sandboxes: array(sandbox()), pagination_metadata: pagination()})
  def response(:expose_port), do: exposed_port()
  def response(:list_ports), do: object("SandboxExposedPorts", %{ports: array(exposed_port())})
  def response(:unexpose_port), do: object("SandboxPortRevoked", %{revoked: boolean()})
  def response(:devices), do: object("SandboxDevices", %{devices: array(device())})
  def response(:boot_device), do: device()
  def response(:create_device), do: device()

  def response(:delete_device),
    do: object("SandboxDeviceDeleted", %{id: %Schema{type: :string}, deleted: %Schema{type: :boolean}})

  def response(:launch_app),
    do: object("SandboxAppLaunch", %{app_id: %Schema{type: :string}, device: %Schema{type: :string}})

  def response(:open_url), do: object("SandboxURLOpened", %{url: %Schema{type: :string}, device: %Schema{type: :string}})

  def response(:device_input) do
    schema =
      object("SandboxDeviceInput", %{
        input: %Schema{type: :string},
        device: %Schema{type: :string, description: "The UDID of the device that received the input."},
        element: %Schema{
          type: :object,
          description:
            "The element a tap by `id` or `label`, or a fill, acted on: its `type`, `label`, `id`, `value`, `enabled` and `frame`."
        },
        screen: device_screen(true)
      })

    %{schema | required: ["device", "input"]}
  end

  def response(:device_ui) do
    schema =
      object("SandboxDeviceUI", %{
        device: %Schema{type: :string, description: "The UDID of the device read."},
        elements:
          array(%Schema{
            type: :object,
            description:
              "An accessibility element: its `AXLabel`, `AXUniqueId`, `AXValue`, `frame` (`x`, `y`, `width`, `height` in points), `role`, `type`, `enabled` and `children`. Absent with `short`."
          }),
        screen: device_screen(false)
      })

    %{schema | required: ["device"]}
  end

  def response(:screenshot),
    do:
      object("SandboxScreenshot", %{
        target: %Schema{type: :string, enum: ["device", "screen"]},
        device: %Schema{type: :string, nullable: true, description: "The device captured; null for the screen."},
        mime_type: %Schema{type: :string},
        width: integer(),
        height: integer()
      })

  def response(:list_prebuilds),
    do: object("Prebuilds", %{prebuilds: array(prebuild()), pagination_metadata: pagination()})

  def response(:list_snapshots),
    do: object("SandboxSnapshots", %{snapshots: array(snapshot()), pagination_metadata: pagination()})

  def response(action) when action in [:show_snapshot, :create_snapshot], do: snapshot()

  def response(:delete_snapshot),
    do: object("SandboxSnapshotDeleted", %{id: %Schema{type: :string, format: "uuid"}, deleted: boolean()})

  def response(:show_prebuild), do: prebuild(true)
  def response(:create_prebuild), do: prebuild()

  def response(:simulators), do: object("Simulators", %{simulators: array(simulator())})
  def response(:create_simulator), do: simulator()
  def response(:install_simulator_app), do: simulator_installed()

  def response(:simulator_logs),
    do:
      object("SimulatorLogs", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        app_id: %Schema{type: :string},
        since_seconds: integer(),
        truncated: %Schema{type: :boolean, description: "Whether the log was cut to its newest lines."},
        logs: %Schema{type: :string, description: "The app's log lines in `log`'s compact style."}
      })

  def response(:open_simulator_view),
    do:
      "SimulatorView"
      |> object(%{
        simulator_id: uuid(),
        url: %Schema{type: :string, description: "The view's HTTPS URL on the sandbox-ports domain."},
        websocket_url: %Schema{
          type: :string,
          description:
            "Connect a WebSocket here with `access_token` as the `X-Tuist-Port-Token` header and `token.<stream_token>` as its subprotocol. It sends H.264 frames and takes touch, key, button, text and paste messages as JSON."
        },
        access_token: %Schema{
          type: :string,
          description: "Admits the caller through the gateway while they keep access to the simulator. A secret."
        },
        stream_token: %Schema{type: :string, description: "The simulator's stream secret, the same for every viewer."},
        dashboard_url: %Schema{
          type: :string,
          description:
            "The simulator's page on the Tuist dashboard, where an account member signed in to Tuist watches and uses it in the browser. Give this link to a person; it holds no secret."
        },
        frame: device_frame()
      })
      |> Map.update!(:required, &List.delete(&1, :frame))

  def response(:open_sandbox_view),
    do:
      object("SandboxView", %{
        sandbox_id: uuid(),
        url: %Schema{type: :string, description: "The view's HTTPS URL on the sandbox-ports domain."},
        websocket_url: %Schema{
          type: :string,
          description:
            "Connect a WebSocket here with `access_token` as the `X-Tuist-Port-Token` header and `token.<stream_token>` as its subprotocol. It sends H.264 frames of the whole screen and takes mouse, scroll, key, text and paste messages as JSON."
        },
        access_token: %Schema{
          type: :string,
          description: "Admits the caller through the gateway while they keep access to the sandbox. A secret."
        },
        stream_token: %Schema{type: :string, description: "The sandbox's stream secret, the same for every viewer."},
        dashboard_url: %Schema{
          type: :string,
          description:
            "The sandbox page's Screen tab on the Tuist dashboard, which shows it live to an account member signed in to Tuist. Give this link to a person; it holds no secret."
        }
      })

  def response(:simulator_crashes),
    do:
      object("SimulatorCrashes", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        crashes:
          array(
            object("SimulatorCrashReport", %{
              name: %Schema{type: :string, description: "Pass it to read the report."},
              app_name: %Schema{type: :string, nullable: true},
              bundle_id: %Schema{type: :string, nullable: true},
              timestamp: %Schema{
                type: :string,
                nullable: true,
                description: "When the app crashed, as the report states it."
              },
              bug_type: %Schema{type: :string, nullable: true, description: "309 for a crash, 298 for a hang."}
            })
          )
      })

  def response(:set_simulator_location),
    do:
      object("SimulatorLocation", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        mode: %Schema{type: :string, description: "`point`, `route`, `scenario` or `cleared`."}
      })

  def response(:push_simulator_notification),
    do:
      object("SimulatorNotificationSent", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        app_id: %Schema{type: :string}
      })

  def response(:simulator_settings),
    do:
      object("SimulatorSettings", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        appearance: %Schema{type: :string, nullable: true, description: "`light` or `dark`."},
        increase_contrast: %Schema{type: :boolean, nullable: true},
        content_size: %Schema{type: :string, nullable: true, description: "The Dynamic Type text size."}
      })

  def response(:simulator_status_bar),
    do:
      object("SimulatorStatusBar", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        cleared: %Schema{type: :boolean, description: "Whether every override was dropped."},
        overrides: %Schema{
          type: :object,
          additionalProperties: true,
          description: "The overrides this call set; earlier ones of other fields stay."
        }
      })

  def response(:simulator_clipboard),
    do:
      object("SimulatorClipboard", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        text: %Schema{type: :string, description: "The pasteboard's text."},
        truncated: %Schema{type: :boolean, description: "Whether the text was cut to its first 900 KB."}
      })

  def response(:set_simulator_clipboard), do: response(:simulator_clipboard)

  def response(:simulator_privacy),
    do:
      object("SimulatorPrivacy", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        action: %Schema{type: :string},
        service: %Schema{type: :string},
        app_id: %Schema{type: :string, nullable: true}
      })

  def response(:simulator_apps),
    do:
      object("SimulatorApps", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        apps:
          array(
            object("SimulatorApp", %{
              app_id: %Schema{type: :string, description: "The bundle identifier."},
              name: %Schema{type: :string, nullable: true},
              version: %Schema{type: :string, nullable: true},
              url_schemes: %Schema{
                type: :array,
                items: %Schema{type: :string},
                description: "The URL schemes the app registered, which open its deep links."
              }
            })
          )
      })

  def response(:simulator_crash),
    do:
      object("SimulatorCrash", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        name: %Schema{type: :string},
        report: %Schema{
          type: :string,
          description:
            "The .ips report: a JSON header line, then the JSON body with the exception and each thread's frames."
        }
      })

  def response(:simulator_network_requests),
    do:
      object("SimulatorNetworkRequests", %{
        requests: array(network_request()),
        cursor: %Schema{type: :string, description: "Pass it as `cursor` to get only what was recorded since."},
        reset: %Schema{
          type: :boolean,
          description: "The capture was cleared, or `cursor` is not this capture's: drop the requests you kept."
        },
        more: %Schema{type: :boolean, description: "More requests are past `cursor` already; ask again at once."},
        paused: %Schema{type: :boolean, description: "Recording is paused."},
        headers_and_bodies: %Schema{
          type: :boolean,
          description: "Requests that start now keep their headers and bodies, not only their metadata."
        }
      })

  def response(:simulator_network_request) do
    header = object("SimulatorNetworkHeader", %{name: %Schema{type: :string}, value: %Schema{type: :string}})

    body =
      object("SimulatorNetworkBody", %{
        size: %Schema{type: :integer, description: "The whole body's size in bytes."},
        mime_type: %Schema{type: :string, nullable: true},
        truncated: %Schema{type: :boolean, description: "`base64` holds only the body's first bytes."},
        base64: %Schema{type: :string}
      })

    summary = network_request()

    %{
      summary
      | title: "SimulatorNetworkRequestDetail",
        properties:
          Map.merge(summary.properties, %{
            request_headers: %{array(header) | nullable: true},
            response_headers: %{array(header) | nullable: true},
            request_body: %{body | nullable: true},
            response_body: %{body | nullable: true}
          }),
        required: Enum.sort(summary.required ++ [:request_headers, :response_headers, :request_body, :response_body])
    }
  end

  def response(:update_simulator_network),
    do:
      object("SimulatorNetworkSettings", %{paused: %Schema{type: :boolean}, headers_and_bodies: %Schema{type: :boolean}})

  def response(:clear_simulator_network), do: object("SimulatorNetworkCleared", %{cleared: boolean()})

  def response(:export_simulator_network_har),
    do:
      object("SimulatorNetworkHar", %{
        mime_type: %Schema{type: :string},
        size_bytes: integer(),
        url: %Schema{type: :string, description: "Where to download the HAR file until `expires_at`."},
        expires_at: timestamp()
      })

  def response(:start_simulator_recording),
    do:
      object("SimulatorRecording", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        recording: boolean(),
        max_seconds: %Schema{type: :integer, description: "The recording stops by itself after this many seconds."}
      })

  def response(:stop_simulator_recording),
    do:
      object("SimulatorRecorded", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        mime_type: %Schema{type: :string},
        size_bytes: integer(),
        url: %Schema{type: :string, description: "Where to download the recording until `expires_at`."},
        expires_at: timestamp()
      })

  def response(:delete_simulator),
    do: object("SimulatorDeleted", %{id: %Schema{type: :string, format: "uuid"}, deleted: boolean()})

  def response(:start_command), do: command()

  def response(:run_command),
    do:
      object("SandboxCommandRun", %{
        id: uuid(),
        status: %Schema{type: :string, description: "`exited`, or `cancelled` when it outlived `timeout_seconds`."},
        exit_code: %Schema{type: :integer, nullable: true},
        stdout: %Schema{type: :string, description: "The last 64 KiB of stdout."},
        stderr: %Schema{type: :string, description: "The last 64 KiB of stderr."},
        stdout_truncated: boolean(),
        stderr_truncated: boolean(),
        timed_out: boolean()
      })

  def response(:cancel_command), do: command()
  def response(:list_commands), do: object("SandboxCommands", %{commands: array(command())})

  def response(:read_command) do
    offset = fn stream ->
      %Schema{
        type: :integer,
        description:
          "Where the next read of #{stream} starts: pass it back as `#{stream}_offset` to continue after this output."
      }
    end

    "SandboxCommandOutput"
    |> object(
      Map.merge(command_fields(), %{
        stdout: %Schema{type: :string},
        stderr: %Schema{type: :string},
        stdout_offset: offset.("stdout"),
        stderr_offset: offset.("stderr"),
        stdout_size: %Schema{type: :integer, description: "The bytes stdout holds so far."},
        stderr_size: %Schema{type: :integer, description: "The bytes stderr holds so far."},
        complete: %Schema{
          type: :boolean,
          description: "Whether the command ended and this read returned the rest of its output."
        }
      })
    )
    |> optional([:background])
  end

  def response(:delete), do: object("SandboxDeleted", %{id: %Schema{type: :string, format: "uuid"}, deleted: boolean()})

  def response(action) when action in [:settings, :update_settings], do: settings()
  def response(:update_egress), do: sandbox()

  def response(:list_egress_policies), do: object("SandboxEgressPolicies", %{egress_policies: array(egress_policy())})

  def response(action)
      when action in [:show_egress_policy, :create_egress_policy, :update_egress_policy, :delete_egress_policy],
      do: egress_policy()

  def response(:egress_log) do
    %{
      object("SandboxEgressLog", %{
        since: timestamp(),
        records: %Schema{
          type: :array,
          items: egress_record(),
          description: "By destination and verdict: refused first, then the busiest, at most 500."
        },
        suggested_egress: %{
          egress()
          | nullable: true,
            description:
              "The sandbox's policy plus the names and addresses observe mode let through, enforcing; null for a sandbox without a policy."
        },
        history_since: %{
          timestamp()
          | nullable: true,
            description: "When the account's egress log starts (at most 30 days back); null without one."
        },
        new_destinations: %Schema{
          type: :array,
          items: %Schema{type: :string},
          description:
            "The destinations in `records` whose `new` is true: names or addresses no sandbox in the account had reached before this sandbox was created. Report them to the user before allowing them."
        }
      })
      | description: "What a sandbox with an egress policy looked up and connected to."
    }
  end

  def response(:analytics) do
    resources = fn title -> object(title, %{vcpus: integer(), memory_gb: number()}) end

    object("SandboxAnalytics", %{
      period: object("SandboxAnalyticsPeriod", %{start: timestamp(), end: timestamp()}),
      bucket: %Schema{
        type: :string,
        description: "`hour` for ranges of up to 36 hours, otherwise `day`: the span of each point."
      },
      vcpu_hours: %Schema{
        type: :number,
        description:
          "vCPU-hours sandboxes were billed for in the range. A Linux sandbox counts the larger of the CPU it used and a quarter vCPU per GiB of its memory; a macOS sandbox counts its vCPUs for each running hour."
      },
      memory_gib_hours: %Schema{
        type: :number,
        description:
          "GiB-hours of memory sandboxes were billed for in the range: each running sandbox's memory for every hour it runs."
      },
      created:
        object("SandboxAnalyticsCount", %{
          count: integer(),
          trend: trend(),
          points: array(object("SandboxAnalyticsCountPoint", %{at: timestamp(), value: integer()}))
        }),
      session_duration: duration("SandboxAnalyticsSessionDuration", "Run sessions that ended in the range."),
      setup: duration("SandboxAnalyticsSetup", "How long Amp Orbs' `.agents/setup` ran."),
      time_to_start: duration("SandboxAnalyticsTimeToStart", "How long sandboxes took to boot (create or restore)."),
      concurrency:
        object("SandboxAnalyticsConcurrency", %{
          limits: resources.("SandboxResourceLimits"),
          # Guaranteed vCPUs, which the limit counts, rounded up.
          in_use: resources.("SandboxResourcesInUse"),
          points:
            array(
              object("SandboxAnalyticsConcurrencyPoint", %{
                at: timestamp(),
                vcpus: integer(),
                memory_gb: number()
              })
            )
        })
    })
  end

  def response(:usage) do
    cents = fn description -> %Schema{type: :integer, description: description} end

    charges = %{
      value_cents: cents.("What the platform's usage is worth at its rate, before credits."),
      early_access_credit_cents: cents.("Usage from before sandbox billing started, covered as early access."),
      trial_credit_cents: cents.("Usage a runner trial covered."),
      free_minutes_credit_cents: cents.("Usage the free monthly runner minutes covered."),
      billed_cents: cents.("What is billed: the value less the three credits.")
    }

    simulator_usage = fn name, devices ->
      object(name, %{
        minutes: %{integer() | description: "Minutes #{devices} ran this period, each counted on its own."},
        previous_period_minutes: %{integer() | description: "Minutes #{devices} ran in the period before."},
        projected_minutes: %{
          integer()
          | nullable: true,
            description: "Where the period lands at its rate so far; null before a tenth of it has passed."
        },
        value_cents: cents.("What their minutes are worth, before credits."),
        trial_credit_cents: cents.("What a runner trial covered."),
        free_minutes_credit_cents: cents.("What the free monthly runner minutes covered."),
        billed_cents: cents.("What is billed: the value less the two credits.")
      })
    end

    object("SandboxUsage", %{
      period:
        object("SandboxUsagePeriod", %{
          start: %Schema{type: :string, format: "date", description: "The billing period's first day."},
          end: %Schema{type: :string, format: "date", description: "The day after the billing period's last day."}
        }),
      currency: %Schema{type: :string, description: "The currency of every `_cents` amount, such as `USD`."},
      value_cents: cents.("What sandboxes, simulators and emulators are worth together, before credits."),
      billed_cents: cents.("What sandboxes, simulators and emulators bill this period together."),
      macos:
        object(
          "SandboxUsageMacOS",
          Map.merge(charges, %{
            minutes: %{integer() | description: "Minutes Macs ran this period."},
            previous_period_minutes: %{integer() | description: "Minutes Macs ran in the period before."},
            projected_minutes: %{
              integer()
              | nullable: true,
                description: "Where the period lands at its rate so far; null before a tenth of it has passed."
            },
            cents_per_minute: %{number() | description: "What a Mac minute costs, whatever its shape."}
          })
        ),
      linux:
        object(
          "SandboxUsageLinux",
          Map.merge(charges, %{
            vcpu_hours: %{number() | description: "vCPU-hours Linux sandboxes were billed for this period."},
            memory_gib_hours: %{number() | description: "GiB-hours of memory Linux sandboxes were billed for."},
            previous_period_vcpu_hours: %{number() | description: "vCPU-hours in the period before."},
            projected_vcpu_hours: %{
              integer()
              | nullable: true,
                description: "Where the period lands at its rate so far; null before a tenth of it has passed."
            },
            cents_per_vcpu_hour: number(),
            cents_per_gib_hour: number()
          })
        ),
      simulators:
        object("SandboxUsageSimulators", %{
          value_cents: cents.("What simulators and emulators are worth since their billing started, before credits."),
          billed_cents: cents.("What simulators and emulators bill this period."),
          cents_per_minute: %{number() | description: "What each simulator or emulator costs for every minute it runs."},
          ios: simulator_usage.("SandboxUsageIOS", "iOS simulators"),
          android: simulator_usage.("SandboxUsageAndroid", "Android emulators")
        }),
      days:
        array(
          object("SandboxUsageDay", %{
            date: %Schema{type: :string, format: "date"},
            value_cents: cents.("What that day's usage is worth, before credits, simulators and emulators included."),
            simulators_value_cents: cents.("What that day's simulators and emulators are worth, before credits.")
          })
        )
    })
  end

  def device,
    do:
      object("SandboxDevice", %{
        id: %Schema{type: :string, description: "An iOS simulator's UDID."},
        name: %Schema{type: :string},
        platform: %Schema{
          type: :string,
          nullable: true,
          description: "`ios`, `watchos`, `tvos`, `xros` and, later, `android`; an open string."
        },
        runtime: %Schema{type: :string, description: "Such as `iOS 27.2`."},
        state: %Schema{type: :string, description: "`Booted`, `Shutdown` or `Booting`; an open string."}
      })

  def command, do: "SandboxCommand" |> object(command_fields()) |> optional([:background])

  defp command_fields do
    %{
      id: uuid(),
      command: %Schema{type: :string},
      cwd: %Schema{type: :string, nullable: true},
      stdin: boolean(),
      status: %Schema{
        type: :string,
        enum: ["running", "exited", "timed_out", "cancelled", "lost"],
        description: "`lost` means the command's process is gone without an exit code, such as after the guest restarted."
      },
      exit_code: %Schema{type: :integer, nullable: true},
      started_at: timestamp(),
      deadline_at: %Schema{
        type: :string,
        format: "date-time",
        description: "When the command is killed. A background command has none: it shows 9999-12-31."
      },
      finished_at: %Schema{type: :string, format: "date-time", nullable: true},
      background: %Schema{
        type: :boolean,
        description:
          "Present and true for a background command: it does not keep the sandbox awake, has no deadline, and its status updates when it is read."
      }
    }
  end

  def simulator,
    do:
      "Simulator"
      |> object(%{
        id: %Schema{type: :string, format: "uuid"},
        platform: %Schema{type: :string, description: "`ios` or `android`; an open string."},
        sandbox_id: %Schema{
          type: :string,
          format: "uuid",
          nullable: true,
          description:
            "The account's sandbox the simulator runs on, a Mac or, for Android, a Linux sandbox, once one was found for it: null while `creating` waits for room, and when `failed`. Pass it to the device tools with `session`."
        },
        session: %Schema{
          type: :string,
          description:
            "The simulator's device set. Pass it as `session` to the device tools, which then see only this simulator."
        },
        device_type: %Schema{type: :string},
        device_id: %Schema{
          type: :string,
          nullable: true,
          description: "The simulator's UDID, or the emulator's adb serial, once created."
        },
        runtime: %Schema{type: :string, nullable: true},
        state: %Schema{
          type: :string,
          description:
            "`creating`, `ready`, or `failed` when its create failed after the create request answered; an open string."
        },
        error_code: %Schema{
          type: :string,
          nullable: true,
          description: "Why a `failed` simulator's create failed, as an error's `code`, such as `fleet_busy`."
        },
        error_message: %Schema{
          type: :string,
          nullable: true,
          description: "What a `failed` simulator's create failed with, as an error's `message`."
        },
        last_active_at: timestamp(),
        inserted_at: timestamp()
      })
      |> Map.update!(:required, &(&1 -- [:platform, :error_code, :error_message]))

  # `platform` is optional, so newer clients read simulators from servers
  # that predate Android.
  def inputs(action) do
    base = %{account_handle: %Schema{type: :string, minLength: 1}}
    base = if action in @device_actions, do: Map.put(base, :session, session_input()), else: base
    %{object(nil, Map.merge(base, fields(action))) | required: required(action)}
  end

  @doc """
  The body of a cloud simulator's device action (`Query.run({:simulator, action}, ...)`):
  the device action's fields without the Mac, session, device or target, which
  come from the simulator named in the path.
  """
  def simulator_inputs(action) do
    from_simulator = [:account_handle, :sandbox_id, :session, :device, :target]
    # A simulator installs apps only through `simulator_install/0`, never from a path on its Mac.
    {dropped, required} = if action == :launch_app, do: {[:app_path], [:app_id]}, else: {[], []}
    schema = inputs(action)

    %{
      schema
      | title: "Simulator" <> Macro.camelize(Atom.to_string(action)),
        properties: Map.drop(schema.properties, from_simulator ++ dropped),
        required: Enum.sort((schema.required -- from_simulator) ++ required)
    }
  end

  @doc """
  The body of a simulator-only action, such as `:set_simulator_location`: its
  fields without the account and simulator, which come from the path.
  """
  def simulator_body(action) do
    schema = inputs(action)

    %{
      schema
      | title: Macro.camelize(Atom.to_string(action)),
        properties: Map.drop(schema.properties, [:account_handle, :simulator_id]),
        required: schema.required -- [:account_handle, :simulator_id]
    }
  end

  def simulator_install,
    do: %{
      object("SimulatorInstall", %{
        preview_id: %Schema{
          type: :string,
          description:
            "A Preview of one of the account's projects that you may read; its iOS simulator build is installed."
        },
        upload_id: %Schema{
          type: :string,
          format: :uuid,
          description: "The `id` of an upload (`POST .../uploads`) you PUT a simulator .app to, as a zip or gzipped tar."
        },
        launch: %Schema{type: :boolean, description: "Launch the app after installing it, restarting a running copy."}
      })
      | required: []
    }

  def simulator_installed,
    do:
      object("SimulatorAppInstalled", %{
        app_id: %Schema{type: :string, description: "The installed app's bundle identifier."},
        device: %Schema{type: :string, description: "The simulator's UDID."},
        launched: boolean()
      })

  def simulator_upload,
    do:
      object("SimulatorUpload", %{
        id: %Schema{type: :string, format: :uuid, description: "Pass it as `upload_id` to install the upload."},
        upload_url: %Schema{
          type: :string,
          description: "Presigned URL to PUT the .app to, as a zip or gzipped tar with the .app at its root."
        },
        expires_at: timestamp()
      })

  def simulator_screenshot,
    do:
      object("SimulatorScreenshot", %{
        device: %Schema{type: :string, description: "The simulator's UDID."},
        mime_type: %Schema{type: :string},
        width: integer(),
        height: integer(),
        data: %Schema{type: :string, format: "byte", description: "The image, base64-encoded."}
      })

  defp session_input,
    do: %Schema{
      type: :string,
      pattern: "^[A-Za-z0-9_-][A-Za-z0-9._-]{0,63}$",
      description:
        "Keeps this agent session's devices apart from other sessions on the same Mac: with it, the device tools see and drive only the devices `create_sandbox_device` made for this session; without it, the Mac's own devices. Any stable name for the session, such as the agent's thread ID. It separates sessions of one account, not accounts."
    }

  defp fields(:list) do
    %{
      page: %Schema{type: :integer, minimum: 1, maximum: 100_000},
      page_size: %Schema{type: :integer, minimum: 1, maximum: 100},
      search: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 200,
        description: "Text the sandbox ID, name, Amp Orb ID or Anthropic session ID contains."
      },
      name: %{name() | description: "Only the sandbox with this exact name."},
      labels: %{
        labels()
        | description:
            "Only sandboxes with every one of these labels, as `labels[key]=value` query parameters (an object in MCP)."
      },
      status: %Schema{type: :string, enum: @statuses},
      vcpus: %Schema{type: :integer, minimum: 1},
      sort_by: %Schema{type: :string, enum: @sorts},
      sort_order: %Schema{type: :string, enum: ["asc", "desc"]}
    }
  end

  defp fields(:settings), do: %{}

  defp fields(:update_settings) do
    %{
      member_limit_enabled: %{
        boolean()
        | description:
            "Whether the per-member limit applies. Turning it on needs `running_sandboxes_per_member`, given now or kept from before."
      },
      running_sandboxes_per_member: %Schema{
        type: :integer,
        minimum: 1,
        nullable: true,
        description:
          "How many sandboxes, Linux and macOS together, each member may run at once. null clears it, which needs the limit off. Kept while the limit is off."
      },
      creator_only_access: %{
        boolean()
        | description:
            "Whether only a sandbox's creator can reach inside it (commands, files, ports, devices). Members and administrators keep listing and deleting every sandbox."
      }
    }
  end

  defp fields(:analytics) do
    %{start: timestamp(), end: timestamp()}
  end

  defp fields(:usage), do: %{}

  defp fields(:create), do: create()

  defp fields(:update_egress) do
    %{
      sandbox_id: uuid(),
      egress: %{
        egress()
        | nullable: true,
          description:
            "The sandbox's whole new egress policy, of its own; null opens it to the internet. Linux only. Pass this or `egress_policy`."
      },
      egress_policy: %Schema{
        type: :string,
        description:
          "One of the account's named egress policies, by name or ID, whose rules the sandbox copies. Pass this or `egress`."
      }
    }
  end

  defp fields(:list_egress_policies), do: %{}

  defp fields(action) when action in [:show_egress_policy, :delete_egress_policy], do: %{policy: policy_ref()}

  defp fields(:create_egress_policy) do
    %{
      name: %Schema{
        type: :string,
        pattern: "^[a-z0-9][a-z0-9-]{0,62}$",
        description: "Lowercase letters, digits and dashes, unique in the account, such as `ci-github`."
      },
      egress: %{egress() | description: "Its rules."},
      default: %Schema{
        type: :boolean,
        description:
          "Make it the default that new Linux sandboxes, those of agent sessions and Amp orbs included, get when they name no policy, replacing the previous default."
      }
    }
  end

  defp fields(:update_egress_policy) do
    :create_egress_policy
    |> fields()
    |> Map.put(:policy, policy_ref())
    |> Map.update!(:egress, &%{&1 | description: "Its new rules. Sandboxes already created keep theirs."})
    |> Map.update!(:default, &%{&1 | description: "Whether it is the default; true replaces the previous default."})
  end

  defp fields(:egress_log) do
    %{
      sandbox_id: uuid(),
      since: %{
        timestamp()
        | description: "The oldest traffic to read, at most 30 days back. Omitted, the last 24 hours."
      }
    }
  end

  defp fields(:extend) do
    %{
      sandbox_id: %Schema{type: :string, format: "uuid"},
      lifetime_seconds: %{
        lifetime()
        | description:
            "The new lifetime, in seconds from now, at most #{div(Sandbox.max_lifetime_seconds(), 3600)} hours. Omitted, the sandbox's current lifetime starts again."
      }
    }
  end

  defp fields(:simulators), do: %{}

  defp fields(:create_simulator) do
    %{
      platform: %Schema{
        type: :string,
        enum: ["ios", "android"],
        description: "`ios` (the default) for an iOS simulator on a Mac, `android` for an Android emulator."
      },
      device:
        device_input(
          "The kind of device: an iOS device type's name, such as `iPhone 18 Pro` (the default), or an Android hardware profile, such as `pixel_7` (the default)."
        ),
      runtime: %Schema{
        type: :string,
        description:
          "iOS only: the runtime to run the simulator on, as Xcode names it, such as `iOS 27.2`. Omitted, it runs the newest runtime the Mac has. A runtime the Mac lacks, or that does not run the device, is refused with those it has."
      },
      wait_seconds: %Schema{
        type: :integer,
        minimum: 0,
        maximum: 60,
        description:
          "How long to wait for the simulator to be ready. One that is not ready by then is answered `creating` and keeps booting; list the simulators until it is `ready` or `failed`. Omitted, the create answers once it is ready, which can take minutes while the hosts are busy."
      }
    }
  end

  defp fields(:delete_simulator), do: %{simulator_id: uuid()}

  defp fields(:simulator_logs) do
    %{
      simulator_id: uuid(),
      app_id: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 255,
        description: "The bundle identifier of the installed app whose log to read."
      },
      since_seconds: %Schema{
        type: :integer,
        minimum: 1,
        maximum: 600,
        description: "How far back to read, in seconds. Defaults to 60."
      }
    }
  end

  defp fields(:simulator_network_requests) do
    %{
      simulator_id: uuid(),
      cursor: %Schema{
        type: :string,
        maxLength: 64,
        description:
          "The `cursor` the last call answered, to get only what was recorded since. Omitted, the newest requests."
      }
    }
  end

  defp fields(:simulator_network_request) do
    %{
      simulator_id: uuid(),
      request_id: %Schema{type: :string, minLength: 1, maxLength: 64, description: "The request's `id` from the list."}
    }
  end

  defp fields(:update_simulator_network) do
    %{
      simulator_id: uuid(),
      paused: %Schema{type: :boolean, description: "Stops recording until set back to false."},
      headers_and_bodies: %Schema{
        type: :boolean,
        description:
          "Keeps headers and bodies (up to 1 MB each) of the requests that start from now on, and their URLs' query values. Authorization and cookie headers stay hidden."
      }
    }
  end

  defp fields(action) when action in [:clear_simulator_network, :export_simulator_network_har],
    do: %{simulator_id: uuid()}

  defp fields(:simulator_crash) do
    %{
      simulator_id: uuid(),
      name: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 255,
        description: "The report's `name`, as the simulator's crash list gives it."
      }
    }
  end

  defp fields(action)
       when action in [:simulator_crashes, :start_simulator_recording, :stop_simulator_recording, :open_simulator_view],
       do: %{simulator_id: uuid()}

  defp fields(:install_simulator_app), do: Map.put(simulator_install().properties, :simulator_id, uuid())

  defp fields(action) when action in [:simulator_clipboard, :simulator_apps], do: %{simulator_id: uuid()}

  defp fields(:set_simulator_location) do
    coordinate = %{
      latitude: %Schema{type: :number, minimum: -90, maximum: 90},
      longitude: %Schema{type: :number, minimum: -180, maximum: 180}
    }

    Map.merge(coordinate, %{
      simulator_id: uuid(),
      route: %Schema{
        type: :array,
        minItems: 2,
        maxItems: 1000,
        items: %{object("SimulatorRoutePoint", coordinate) | required: [:latitude, :longitude]},
        description: "Points the device travels between, in order, at `speed_mps`; it keeps the last one."
      },
      speed_mps: %Schema{
        type: :number,
        minimum: 0.1,
        maximum: 1000,
        description: "A route's speed in meters a second. Defaults to 20."
      },
      scenario: %Schema{
        type: :string,
        enum: Devices.location_scenarios(),
        description: "One of Xcode's moving location scenarios, which loops."
      },
      clear: %Schema{type: :boolean, description: "Stop any route and drop the simulated location."}
    })
  end

  defp fields(:push_simulator_notification) do
    %{
      simulator_id: uuid(),
      app_id: %Schema{type: :string, minLength: 1, maxLength: 255, description: "The installed app's bundle identifier."},
      payload: %Schema{
        type: :object,
        additionalProperties: true,
        description:
          ~s(The APNs payload, at most 4096 bytes as JSON, with an `aps` object, such as {"aps": {"alert": {"title": "Hi", "body": "There"}, "badge": 1}}; other keys reach the app as its user info.)
      }
    }
  end

  defp fields(:simulator_settings) do
    %{
      simulator_id: uuid(),
      appearance: %Schema{type: :string, enum: ["light", "dark"]},
      increase_contrast: %Schema{type: :boolean, description: "The Increase Contrast accessibility setting."},
      content_size: %Schema{
        type: :string,
        enum: Devices.content_sizes(),
        description: "The Dynamic Type text size; `accessibility-*` are the larger accessibility sizes."
      }
    }
  end

  defp fields(:simulator_status_bar) do
    %{
      simulator_id: uuid(),
      time: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 64,
        description: "The time shown, such as `9:41`; an ISO 8601 date and time sets the date too."
      },
      data_network: %Schema{
        type: :string,
        enum: ~w(hide wifi 3g 4g lte lte-a lte+ 5g 5g+ 5g-uwb 5g-uc)
      },
      wifi_mode: %Schema{type: :string, enum: ~w(searching failed active)},
      wifi_bars: %Schema{type: :integer, minimum: 0, maximum: 3},
      cellular_mode: %Schema{type: :string, enum: ~w(notSupported searching failed active)},
      cellular_bars: %Schema{type: :integer, minimum: 0, maximum: 4},
      operator_name: %Schema{type: :string, maxLength: 64, description: "The carrier's name; empty hides it."},
      battery_state: %Schema{type: :string, enum: ~w(charging charged discharging)},
      battery_level: %Schema{type: :integer, minimum: 0, maximum: 100},
      clear: %Schema{type: :boolean, description: "Drop every override instead of setting any."}
    }
  end

  defp fields(:set_simulator_clipboard) do
    %{
      simulator_id: uuid(),
      text: %Schema{type: :string, maxLength: 100_000, description: "The text to put on the pasteboard."}
    }
  end

  defp fields(:simulator_privacy) do
    %{
      simulator_id: uuid(),
      action: %Schema{
        type: :string,
        enum: ~w(grant revoke reset),
        description: "`grant` or `revoke` without a prompt, or `reset` so the app asks again."
      },
      service: %Schema{
        type: :string,
        enum: Devices.privacy_services(),
        description: "The permission; `all` is every one."
      },
      app_id: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 255,
        description: "The installed app's bundle identifier. Optional only for `reset`, which then resets every app."
      }
    }
  end

  defp fields(:create_device) do
    %{
      sandbox_id: uuid(),
      device:
        device_input(
          "The kind of device, by its device type's name, such as `iPhone 18 Pro`, as `list_sandbox_devices` names the Mac's devices."
        )
    }
  end

  defp fields(:delete_device) do
    %{
      sandbox_id: uuid(),
      device: %Schema{
        type: :string,
        # A simulator's UDID, or the adb serial of a Linux sandbox's emulator.
        pattern:
          "^([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}|127\\.0\\.0\\.1:[0-9]{1,5})$",
        description: "The ID of a device `create_sandbox_device` made."
      }
    }
  end

  defp fields(:boot_device) do
    %{sandbox_id: uuid(), device: device_input("The device to boot, by name (such as `iPhone 18 Pro`) or ID.")}
  end

  defp fields(:launch_app) do
    %{
      sandbox_id: uuid(),
      device: device_input("The device, by name or ID. Defaults to the booted one."),
      app_id: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 255,
        description:
          "The app's identifier: on iOS its bundle identifier. Optional with `app_path`, which names the .app it is read from."
      },
      app_path: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 1024,
        description:
          "An .app built in the sandbox, such as `build/dd/Build/Products/Debug-iphonesimulator/App.app` under the synced `root`, to install before launching. Absolute, or relative to the sandbox's workspace."
      }
    }
  end

  defp fields(:open_url) do
    %{
      sandbox_id: uuid(),
      url: %Schema{type: :string, minLength: 1, maxLength: 2048, description: "A web URL or the app's deep link."},
      device: device_input("The device, by name or ID. Defaults to the booted one.")
    }
  end

  defp fields(:device_input) do
    point = fn description -> %Schema{type: :number, minimum: 0, description: description} end

    %{
      sandbox_id: uuid(),
      device: device_input("A booted device, by name or ID. Defaults to the booted one."),
      input: %Schema{
        type: :string,
        enum: ["tap", "fill", "swipe", "type", "key", "button", "pinch", "rotate"],
        description:
          "`tap` (`x` and `y`, or an element's `id` or `label`), `fill` (a text field's `id`, `label`, or `x` and `y` inside it, and `text` to replace its text with), `swipe` (from `x`, `y` to `end_x`, `end_y`), `type` (`text` into the focused field), `key` (`key`), `button` (`button`), `pinch` (`scale`, centered on `x`, `y` or the screen) or `rotate` the device (`direction`)."
      },
      then_describe: %Schema{
        type: :boolean,
        description:
          "Wait for the screen to stop changing (up to 5 seconds) and answer it as `screen`: what changed, what to act on next with ready `input` arguments, what is disabled and the text on screen."
      },
      wait_seconds: %Schema{
        type: :number,
        minimum: 0,
        maximum: 30,
        description:
          "How long a tap or fill by `id` or `label`, or a fill at `x` and `y`, waits for exactly one enabled element to appear. Default 5."
      },
      scale: %Schema{
        type: :number,
        minimum: 0.05,
        maximum: 10,
        description: "A pinch's end distance between the fingers over their start: above 1 zooms in, below 1 out."
      },
      direction: %Schema{
        type: :string,
        enum: ["left", "right"],
        description: "Which way `rotate` turns the device, a quarter turn."
      },
      x: point.("Points from the left, as the accessibility tree's frames give them; not screenshot pixels."),
      y: point.("Points from the top."),
      end_x: point.("Where a swipe ends, in points from the left."),
      end_y: point.("Where a swipe ends, in points from the top."),
      id: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 200,
        description: "Tap or fill the element with this exact accessibility identifier."
      },
      label: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 200,
        description: "Tap or fill the element with this exact accessibility label."
      },
      text: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 2000,
        description: "Text to type into the focused field, or a filled field's new text."
      },
      key: %Schema{
        type: :integer,
        minimum: 0,
        maximum: 255,
        description: "A HID usage code, such as 40 for Return or 42 for Backspace."
      },
      button: %Schema{type: :string, enum: ["home", "lock", "side-button", "siri", "apple-pay"]}
    }
  end

  defp fields(:device_ui) do
    %{
      sandbox_id: uuid(),
      device: device_input("A booted device, by name or ID. Defaults to the booted one."),
      short: %Schema{
        type: :boolean,
        description:
          "Answer `screen` (what to act on, with ready `input` arguments, what is disabled and the text) instead of the whole tree, about a tenth of its size."
      }
    }
  end

  defp fields(:screenshot) do
    %{
      sandbox_id: uuid(),
      target: %Schema{
        type: :string,
        enum: ["device", "screen"],
        description: "`device` (default) captures a booted device; `screen` the sandbox's whole screen."
      },
      device: device_input("With `target: device`, the device by name or ID. Defaults to the booted one.")
    }
  end

  defp fields(:list_prebuilds) do
    %{
      page: %Schema{type: :integer, minimum: 1, maximum: 100_000},
      page_size: %Schema{type: :integer, minimum: 1, maximum: 100}
    }
  end

  defp fields(:start_command) do
    %{
      sandbox_id: uuid(),
      command: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 16_384,
        description: "A shell script run with `/bin/bash -l`, or the program to run when `args` is given."
      },
      args: %Schema{
        type: :array,
        items: %Schema{type: :string},
        description: "Run `command` with these arguments directly, without shell interpretation."
      },
      env: %Schema{
        type: :object,
        additionalProperties: %Schema{type: :string},
        description: "Environment variables for the command: names of letters, digits and underscores, to string values."
      },
      cwd: %Schema{type: :string, minLength: 1, description: "Working directory. Defaults to the sandbox's workspace."},
      timeout_seconds: %Schema{
        type: :integer,
        minimum: 1,
        maximum: 21_600,
        description: "Kill the command after this many seconds (default one hour, at most six)."
      },
      command_id: %{
        uuid()
        | description:
            "A UUID you choose. Starting again with the same one answers the command the first start began instead of starting another."
      },
      background: background_input()
    }
  end

  defp fields(:run_command) do
    :start_command
    |> fields()
    |> Map.drop([:command_id, :background])
    |> Map.put(:timeout_seconds, %Schema{
      type: :integer,
      minimum: 1,
      maximum: 40,
      description: "Cancel the command after this many seconds (default 30, at most 40)."
    })
  end

  defp fields(:read_command) do
    offset = %Schema{type: :integer, minimum: 0}

    %{
      sandbox_id: uuid(),
      command_id: uuid(),
      stdout_offset: offset,
      stderr_offset: offset,
      wait_seconds: %Schema{type: :integer, minimum: 0, maximum: 40},
      max_bytes: %Schema{type: :integer, minimum: 1, maximum: 65_536}
    }
  end

  defp fields(:cancel_command), do: %{sandbox_id: uuid(), command_id: uuid()}

  defp fields(:show_prebuild), do: %{prebuild_id: %Schema{type: :string, format: "uuid"}}

  defp fields(:list_snapshots), do: fields(:list_prebuilds)

  defp fields(action) when action in [:show_snapshot, :delete_snapshot],
    do: %{snapshot_id: %Schema{type: :string, format: "uuid"}}

  defp fields(:create_snapshot) do
    %{
      sandbox_id: uuid(),
      name: %Schema{type: :string, minLength: 1, maxLength: 255, description: "A label for the snapshot."},
      expires_in_seconds: %Schema{
        type: :integer,
        minimum: 3600,
        maximum: 30 * 86_400,
        default: 7 * 86_400,
        description: "How long the snapshot is kept, in seconds: a week by default, an hour to 30 days."
      },
      memory: %Schema{
        type: :boolean,
        default: false,
        description:
          "Linux only: keep the sandbox's memory too, so sandboxes created from the snapshot on the host that saved it start with its processes (a dev server, a warm build) still running instead of booting its disks. Off, only the disks are kept."
      }
    }
  end

  defp fields(:create_prebuild) do
    %{
      repository: repository_input(),
      platform: %Schema{
        type: :string,
        enum: ["darwin", "linux"],
        description:
          "`darwin` (default) builds the Mac snapshot with the `[sandbox.macos] prebuild` script the repository's `tuist.toml` names; `linux` the Linux snapshot with the setup script of the account's Linux Claude Code environment."
      },
      xcode_version: %Schema{
        type: :string,
        nullable: true,
        description:
          "`darwin` only: the Xcode whose snapshot to build. Omitted with `os_version`, the Xcode and macOS the repository's `[sandbox.macos]` table pins (`xcode`, `os`), else the default Xcode."
      },
      os_version: %{
        os_version()
        | description:
            "`darwin` only: the macOS release whose snapshot to build, such as `macos-27`, next to `xcode_version`. Omitted, the release the repository pins when `xcode_version` is omitted too, else the default release when that serves the Xcode, else `macos-26`."
      }
    }
  end

  defp fields(:expose_port) do
    Map.merge(fields(:unexpose_port), %{
      visibility: %Schema{
        type: :string,
        enum: ["members", "public"],
        description: "`members` (the default for a new exposure) or `public`; omitted keeps the current one."
      },
      rotate_token: %Schema{
        type: :boolean,
        description: "Revoke every access token of the exposure and return a new one."
      },
      wake: wake_input(),
      cross_origin: cross_origin_input()
    })
  end

  defp fields(:unexpose_port) do
    %{sandbox_id: uuid(), port: %Schema{type: :integer, minimum: 1, maximum: 65_535}}
  end

  defp fields(_action) do
    %{sandbox_id: uuid()}
  end

  defp required(action)
       when action in [
              :list,
              :analytics,
              :usage,
              :create,
              :list_prebuilds,
              :list_snapshots,
              :simulators,
              :settings,
              :update_settings
            ], do: [:account_handle]

  defp required(action) when action in [:show_snapshot, :delete_snapshot], do: [:account_handle, :snapshot_id]

  defp required(:create_simulator), do: [:account_handle]
  defp required(:delete_simulator), do: [:account_handle, :simulator_id]
  defp required(:install_simulator_app), do: [:account_handle, :simulator_id]
  defp required(:simulator_logs), do: [:account_handle, :simulator_id, :app_id]
  defp required(:simulator_crash), do: [:account_handle, :simulator_id, :name]
  defp required(:simulator_network_request), do: [:account_handle, :simulator_id, :request_id]

  defp required(action)
       when action in [
              :simulator_network_requests,
              :update_simulator_network,
              :clear_simulator_network,
              :export_simulator_network_har
            ], do: [:account_handle, :simulator_id]

  defp required(:push_simulator_notification), do: [:account_handle, :simulator_id, :app_id, :payload]
  defp required(:set_simulator_clipboard), do: [:account_handle, :simulator_id, :text]
  defp required(:simulator_privacy), do: [:account_handle, :simulator_id, :action, :service]

  defp required(action)
       when action in [
              :simulator_clipboard,
              :simulator_apps,
              :set_simulator_location,
              :simulator_settings,
              :simulator_status_bar
            ], do: [:account_handle, :simulator_id]

  defp required(action)
       when action in [:simulator_crashes, :start_simulator_recording, :stop_simulator_recording, :open_simulator_view],
       do: [:account_handle, :simulator_id]

  defp required(:show_prebuild), do: [:account_handle, :prebuild_id]
  defp required(:create_prebuild), do: [:account_handle, :repository]

  defp required(action) when action in [:create_device, :boot_device, :delete_device],
    do: [:account_handle, :sandbox_id, :device]

  defp required(action) when action in [:start_command, :run_command], do: [:account_handle, :sandbox_id, :command]

  defp required(action) when action in [:read_command, :cancel_command], do: [:account_handle, :sandbox_id, :command_id]

  defp required(:open_url), do: [:account_handle, :sandbox_id, :url]
  defp required(:update_egress), do: [:account_handle, :sandbox_id]
  defp required(:list_egress_policies), do: [:account_handle]
  defp required(action) when action in [:show_egress_policy, :delete_egress_policy], do: [:account_handle, :policy]
  defp required(:create_egress_policy), do: [:account_handle, :name, :egress]
  defp required(:update_egress_policy), do: [:account_handle, :policy]
  defp required(:device_input), do: [:account_handle, :sandbox_id, :input]
  defp required(action) when action in [:expose_port, :unexpose_port], do: [:account_handle, :sandbox_id, :port]
  defp required(_action), do: [:account_handle, :sandbox_id]

  def parameters(action) do
    schema = inputs(action)

    # By name, which is also the order paths name their parameters in, except a
    # request's: it comes last, after its simulator.
    schema.properties
    |> Enum.sort_by(fn {key, _type} -> {key == :request_id, key} end)
    |> Enum.map(fn {key, type} ->
      location =
        if key in [:account_handle, :sandbox_id, :prebuild_id, :simulator_id, :snapshot_id, :request_id],
          do: :path,
          else: :query

      parameter = [in: location, type: type, required: key in schema.required]
      # An object in the query, such as `labels`, is sent as `labels[key]=value`.
      if type.type == :object, do: {key, parameter ++ [style: :deepObject, explode: true]}, else: {key, parameter}
    end)
  end

  defdelegate json_schema(schema), to: Tuist.Runners.CacheVolumes.Schemas

  defp duration(title, description) do
    ms = %Schema{type: :integer, nullable: true}

    %{
      object(title, %{
        count: integer(),
        avg_ms: integer(),
        p50_ms: integer(),
        p90_ms: integer(),
        p99_ms: integer(),
        trend_avg: trend(),
        trend_p50: trend(),
        trend_p90: trend(),
        trend_p99: trend(),
        points: array(object(title <> "Point", %{at: timestamp(), avg_ms: ms, p50_ms: ms, p90_ms: ms, p99_ms: ms}))
      })
      | description: description <> " Points without any have null figures."
    }
  end

  defp trend,
    do: %Schema{
      type: :number,
      description: "Percent change against the range of the same length before it; 0 when either is 0."
    }

  defp object(title, fields),
    do: %Schema{
      title: title,
      type: :object,
      properties: fields,
      required: Enum.sort(Map.keys(fields)),
      additionalProperties: false
    }

  defp uuid, do: %Schema{type: :string, format: "uuid"}

  # `Tuist.Sandboxes.DeviceFrame.api/1`. Lengths are fractions of the screen's
  # height in its native orientation.
  defp device_frame do
    fraction = %Schema{type: :number, minimum: 0}

    %{
      object("SimulatorDeviceFrame", %{
        kind: %Schema{
          type: :string,
          description: "The device family, such as `iphone`, `ipad`, `pixel` or `android-tablet`."
        },
        screen_width: %Schema{type: :integer, description: "The screen's width in pixels in its native orientation."},
        screen_height: %Schema{type: :integer, description: "The screen's height in pixels in its native orientation."},
        bezel_x: %{fraction | description: "The bezel beside the screen."},
        bezel_y: %{fraction | description: "The bezel above and below the screen."},
        radius: %{fraction | description: "The screen's corner radius."},
        body_radius: %{fraction | description: "The body's corner radius."},
        home_button: %Schema{type: :boolean, description: "Whether a home button sits below the screen."},
        cutout:
          "SimulatorDeviceFrameCutout"
          |> object(%{
            kind: %Schema{type: :string, description: "`island`, `notch` or `hole`."},
            width: fraction,
            height: fraction,
            top: %{fraction | description: "From the screen's top edge."}
          })
          |> Map.put(:nullable, true),
        buttons: %Schema{
          type: :array,
          items:
            object("SimulatorDeviceFrameButton", %{
              side: %Schema{type: :string, description: "`left`, `right` or `top`."},
              start: %Schema{type: :number, description: "Where it starts along its side, as a percentage of the frame."},
              length: %Schema{type: :number, description: "Its length along its side, as a percentage of the frame."}
            })
        }
      })
      | description:
          "The device's frame for drawing around the stream: bezels, corner radii, the camera cutout and the side buttons. The one on the top edge, or else the first on the right, is the side (lock) button."
    }
  end

  defp repository_input,
    do: %Schema{
      type: :string,
      minLength: 3,
      maxLength: 500,
      description:
        "The repository: a github.com `owner/name` connected to one of the account's projects, or a GitLab project as `<host>/<path>` (such as `gitlab.com/group/app`) that the API token of the account's GitLab connection for that instance reads. A clone URL of either works too."
    }

  defp device_input(description), do: %Schema{type: :string, minLength: 1, maxLength: 200, description: description}
  # What `Tuist.Sandboxes.DeviceActions.screen/2` answers. After an input it
  # also says whether the screen changed and settled.
  defp device_screen(after_input?) do
    element = %Schema{
      type: :object,
      description: "An element's `type`, and its `label`, `id` and `value` when it has them."
    }

    affordance = %Schema{
      type: :object,
      description:
        "An enabled element to act on, as `element`, with `input`: the exact `input` arguments that act on it (a `fill` for a text field, else a `tap`, by `id`, `label` or point)."
    }

    fields = %{
      affordances: array(affordance),
      disabled: array(element),
      text: array(%Schema{type: :string, description: "Text on screen outside the affordances, in reading order."}),
      keyboard: %Schema{
        type: :boolean,
        description: "The keyboard is up. Its keys are not affordances: enter text with `type` or `fill`."
      },
      truncated: %Schema{type: :boolean, description: "A list was cut to its first entries."}
    }

    fields =
      if after_input?,
        do:
          Map.merge(fields, %{
            changed: %Schema{type: :boolean, description: "The screen differs from before the input."},
            settled: %Schema{
              type: :boolean,
              description: "The screen stopped changing for 300 ms; false when it still changed after 5 seconds."
            },
            settle_ms: integer()
          }),
        else: fields

    %{
      object(nil, fields)
      | description:
          if(after_input?,
            do: "With `then_describe`: the screen the input left, once it stopped changing.",
            else: "With `short`: the screen reduced to what an agent acts on, instead of `elements`."
          )
    }
  end

  # A request a simulator's app made, as its network capture recorded it.
  defp network_request do
    nullable_ms = %Schema{type: :integer, nullable: true}

    object("SimulatorNetworkRequest", %{
      id: %Schema{type: :string, description: "Names the request to get it with its headers and bodies."},
      app_id: %Schema{type: :string, description: "The bundle identifier of the app that made it."},
      method: %Schema{type: :string},
      url: %Schema{
        type: :string,
        description: "With query values replaced by `*` unless the request kept its headers and bodies."
      },
      state: %Schema{
        type: :string,
        enum: ["pending", "complete", "failed"],
        description: "`failed` got no response, `error` says why."
      },
      status: %Schema{type: :integer, nullable: true, description: "The HTTP status."},
      error: %Schema{type: :string, nullable: true},
      started_at: %{timestamp() | nullable: true},
      started_at_ms: %Schema{
        type: :integer,
        nullable: true,
        description: "When it started, in milliseconds since the Unix epoch, to order requests within a second."
      },
      duration_ms: nullable_ms,
      request_bytes: nullable_ms,
      response_bytes: nullable_ms,
      mime_type: %Schema{type: :string, nullable: true},
      protocol: %Schema{type: :string, nullable: true, description: "Such as `h2` or `http/1.1`."},
      timing: %Schema{
        type: :object,
        nullable: true,
        description: "Milliseconds in each phase; null when it did not happen, such as on a reused connection.",
        properties: Map.new([:dns, :connect, :tls, :send, :wait, :receive], &{&1, nullable_ms}),
        required: [:connect, :dns, :receive, :send, :tls, :wait],
        additionalProperties: false
      },
      headers_and_bodies: %Schema{
        type: :boolean,
        description: "It was recorded with its headers and bodies, which getting it returns."
      }
    })
  end

  defp array(items), do: %Schema{type: :array, items: items}
  defp integer, do: %Schema{type: :integer}
  defp number, do: %Schema{type: :number}
  defp boolean, do: %Schema{type: :boolean}
  defp timestamp, do: %Schema{type: :string, format: "date-time"}
end
