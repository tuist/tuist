defmodule TuistWeb.Internal.RunnerImageReleasesControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.OIDC
  alias Tuist.Repo
  alias Tuist.Runners.ImageLineHold
  alias Tuist.Runners.ImageRollout
  alias Tuist.Runners.ImageRollouts
  alias Tuist.Runners.LineImages

  @path "/api/internal/runners/image-releases"
  @workflow_ref "tuist/tuist/.github/workflows/runner-image-release.yml@refs/heads/main"

  @claims %{
    "repository" => "tuist/tuist",
    "job_workflow_ref" => @workflow_ref,
    "ref" => "refs/heads/main",
    "environment" => "server-k8s-production",
    "run_id" => "1"
  }

  setup do
    stub(Environment, :deploy_env_name, fn -> "production" end)
    stub(Environment, :prod?, fn -> true end)
    stub(FunWithFlags, :get_flag, fn _name -> %FunWithFlags.Flag{name: :runner_image_candidate_rollout, gates: []} end)
    stub(LineImages, :pin, fn _images -> :ok end)

    # Only a token minted for the endpoint's audience verifies; its claims are the test's.
    stub(OIDC, :github_actions_claims, fn
      "token:" <> name, "tuist-runner-image-release" -> {:ok, Map.merge(@claims, claims_for(name))}
      _token, _audience -> {:error, :invalid_token}
    end)

    :ok
  end

  defp claims_for("release"), do: %{}
  defp claims_for("canary"), do: %{"environment" => "server-k8s-canary"}

  defp claims_for("other-workflow"),
    do: %{"job_workflow_ref" => "tuist/tuist/.github/workflows/server-deployment.yml@refs/heads/main"}

  defp claims_for("branch"),
    do: %{
      "job_workflow_ref" => "tuist/tuist/.github/workflows/runner-image-release.yml@refs/heads/x",
      "ref" => "refs/heads/x"
    }

  defp claims_for("fork"), do: %{"repository" => "someone/tuist"}

  defp claims_for("linux"),
    do: %{"job_workflow_ref" => "tuist/tuist/.github/workflows/linux-runner-image-release.yml@refs/heads/main"}

  defp claims_for("probes"),
    do: %{"job_workflow_ref" => "tuist/tuist/.github/workflows/runner-image-line-probes.yml@refs/heads/main"}

  defp image(char), do: "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate(char, 64)

  defp body(release, target \\ image("b"), extra \\ %{}) do
    Map.merge(
      %{
        "release" => release,
        "lines" => [
          %{
            "line" => "bundle-27.stacked",
            "candidate_pool" => "tuist-runner-pool-macos-ber1-bundle-27-candidate",
            "baseline_image" => image("a"),
            "target_image" => target
          }
        ]
      },
      extra
    )
  end

  defp report(conn, token, body) do
    conn
    |> put_req_header("authorization", "Bearer " <> token)
    |> post(@path, body)
  end

  test "starts a progressive rollout of the release, and a re-run returns it", %{conn: conn} do
    created = conn |> report("token:release", body("0.84.0")) |> json_response(201)
    assert %{"release" => "0.84.0", "mode" => "progressive", "status" => "running"} = created

    rollout = Repo.get!(ImageRollout, created["id"])

    assert [%{line: "bundle-27.stacked", baseline_image: baseline, target_image: target}] =
             ImageRollouts.lines(rollout)

    assert {baseline, target} == {image("a"), image("b")}

    assert %{"id" => id} = build_conn() |> report("token:release", body("0.84.0")) |> json_response(200)
    assert id == created["id"]
  end

  test "a line an operator holds is neither pinned nor rolled out", %{conn: conn} do
    %{line: "bundle-pre.stacked", image: image("c"), reason: "clone failures", held_by: "marek@tuist.dev"}
    |> ImageLineHold.create_changeset()
    |> Repo.insert!()

    expect(LineImages, :pin, fn images ->
      assert images == %{"bundle-27.stacked" => image("a")}
      :ok
    end)

    held = %{
      "line" => "bundle-pre.stacked",
      "candidate_pool" => "tuist-runner-pool-macos-ber1-bundle-pre-candidate",
      "baseline_image" => image("c"),
      "target_image" => image("d")
    }

    release = body("0.92.0")
    created = conn |> report("token:release", %{release | "lines" => release["lines"] ++ [held]}) |> json_response(201)

    assert [%{line: "bundle-27.stacked"}] = ImageRollouts.lines(Repo.get!(ImageRollout, created["id"]))
  end

  # The chart renders a line's pools on whatever the ConfigMap holds, so a
  # baseline must be a Tuist runner image pinned by digest, like the target.
  for baseline <- [
        "ghcr.io/tuist/tuist-runner:latest",
        "docker.io/attacker/runner@sha256:" <> String.duplicate("a", 64),
        "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("a", 64) <> "\nimage: x"
      ] do
    test "refuses a baseline image #{inspect(baseline)} and pins nothing", %{conn: conn} do
      reject(LineImages, :pin, 1)
      line = %{hd(body("0.85.0")["lines"]) | "baseline_image" => unquote(baseline)}

      assert %{"error" => error} =
               conn |> report("token:release", %{body("0.85.0") | "lines" => [line]}) |> json_response(422)

      assert error =~ "baseline_image"
      assert Repo.aggregate(ImageRollout, :count) == 0
    end
  end

  test "a release whose images changed supersedes its rollout", %{conn: conn} do
    %{"id" => first} = conn |> report("token:release", body("0.84.0")) |> json_response(201)
    %{"id" => second} = build_conn() |> report("token:release", body("0.84.0", image("c"))) |> json_response(201)

    assert second != first
    assert Repo.get!(ImageRollout, first).status == :superseded
  end

  test "re-running an older release returns its rollout without superseding the newer one", %{conn: conn} do
    %{"id" => older} = conn |> report("token:release", body("0.84.0")) |> json_response(201)
    %{"id" => newer} = build_conn() |> report("token:release", body("0.84.1", image("c"))) |> json_response(201)

    assert %{"id" => ^older, "status" => "superseded"} =
             build_conn() |> report("token:release", body("0.84.0")) |> json_response(200)

    assert ImageRollouts.active_rollout().id == newer
  end

  test "a release that skips staging is expedited and does not wait for the hosts", %{conn: conn} do
    assert %{"mode" => "expedited", "lines" => [%{"staged" => true}]} =
             conn |> report("token:release", body("0.84.0", image("b"), %{"skip_staging" => true})) |> json_response(201)
  end

  test "the line probes record their results on the release's rollout, from their own workflow only", %{conn: conn} do
    conn |> report("token:release", body("0.84.0")) |> json_response(201)
    probes = %{"release" => "0.84.0", "results" => [%{"line" => "bundle-27.stacked", "result" => "passed", "url" => "u"}]}
    path = @path <> "/probes"

    for name <- ["release", "canary"] do
      assert build_conn()
             |> put_req_header("authorization", "Bearer token:" <> name)
             |> post(path, probes)
             |> json_response(401)
    end

    assert %{"recorded" => 1} =
             build_conn()
             |> put_req_header("authorization", "Bearer token:probes")
             |> post(path, probes)
             |> json_response(200)

    assert [%{probe_status: :passed, probe_url: "u"}] = ImageRollouts.lines(ImageRollouts.active_rollout())

    unknown = put_in(probes, ["results", Access.at(0), "line"], "26.6.stacked")

    assert build_conn()
           |> put_req_header("authorization", "Bearer token:probes")
           |> post(path, unknown)
           |> json_response(422)
  end

  test "the Linux release workflow starts a Linux rollout of Linux lines only, beside the macOS one", %{conn: conn} do
    %{"id" => macos} = conn |> report("token:release", body("0.84.0")) |> json_response(201)

    linux_body = %{
      "release" => "0.84.0",
      "lines" => [
        %{
          "line" => "linux.4vcpu-16gb",
          "candidate_pool" => "tuist-runner-pool-linux-4vcpu-16gb-candidate",
          "baseline_image" => "ghcr.io/tuist/tuist-linux-runner@sha256:" <> String.duplicate("a", 64),
          "target_image" => "ghcr.io/tuist/tuist-linux-runner@sha256:" <> String.duplicate("b", 64)
        }
      ]
    }

    assert %{"error" => error} = build_conn() |> report("token:linux", body("0.84.0")) |> json_response(422)
    assert error =~ "not a linux line"
    assert build_conn() |> report("token:release", linux_body) |> json_response(422)

    # The same version number as the macOS release: still its own rollout.
    assert %{"platform" => "linux", "id" => linux} =
             build_conn() |> report("token:linux", linux_body) |> json_response(201)

    assert linux != macos
    assert ImageRollouts.active_rollout(:macos).id == macos
    assert ImageRollouts.active_rollout(:linux).id == linux

    # The line probes name the platform whose release they vouch for.
    probes = %{
      "release" => "0.84.0",
      "platform" => "linux",
      "results" => [%{"line" => "linux.4vcpu-16gb", "result" => "passed"}]
    }

    assert %{"recorded" => 1} =
             build_conn()
             |> put_req_header("authorization", "Bearer token:probes")
             |> post(@path <> "/probes", probes)
             |> json_response(200)

    assert [%{probe_status: :passed}] = ImageRollouts.lines(ImageRollouts.active_rollout(:linux))
    assert [%{probe_status: :pending}] = ImageRollouts.lines(ImageRollouts.active_rollout(:macos))
  end

  test "refuses tokens from another environment, workflow, branch or repository", %{conn: conn} do
    for name <- ["canary", "other-workflow", "branch", "fork"] do
      assert build_conn() |> report("token:" <> name, body("0.84.0")) |> json_response(401)
    end

    assert conn |> report("not-a-token", body("0.84.0")) |> json_response(401)
    assert build_conn() |> post(@path, body("0.84.0")) |> json_response(401)
    assert ImageRollouts.active_rollout() == nil
  end

  test "refuses lines it cannot roll out", %{conn: conn} do
    unpinned = body("0.84.0", "ghcr.io/tuist/tuist-runner:macos-bundle-27-0.84.0-stacked")
    assert %{"error" => error} = conn |> report("token:release", unpinned) |> json_response(422)
    assert error =~ "digest"

    not_candidate =
      put_in(body("0.84.0"), ["lines", Access.at(0), "candidate_pool"], "tuist-runner-pool-macos-ber1-bundle-27")

    assert build_conn() |> report("token:release", not_candidate) |> json_response(422)

    assert build_conn() |> report("token:release", %{"release" => "0.84.0", "lines" => []}) |> json_response(422)
    assert ImageRollouts.active_rollout() == nil
  end
end
