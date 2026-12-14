package main

import (
	"os"
	"strings"
	"testing"

	"github.com/google/cel-go/cel"
	"github.com/google/cel-go/ext"
	"sigs.k8s.io/yaml"
)

// Exercise the rendered trust policy, not a second copy of its expressions.
// GitHub emits job_workflow_ref only for reusable workflows; workflow_ref
// otherwise identifies the job. A reusable caller must never lend its role.
func TestOIDCWorkflowIdentity(t *testing.T) {
	raw, err := os.ReadFile("../clusterclass-tuist.yaml")
	if err != nil {
		t.Fatal(err)
	}
	var cc clusterClass
	for _, doc := range strings.Split(string(raw), "\n---\n") {
		var meta struct{ Kind string }
		if err := yaml.Unmarshal([]byte(doc), &meta); err != nil {
			t.Fatal(err)
		}
		if meta.Kind == "ClusterClass" {
			if err := yaml.Unmarshal([]byte(doc), &cc); err != nil {
				t.Fatal(err)
			}
		}
	}
	var template string
	for _, patch := range cc.Spec.Patches {
		if patch.Name == "GitHubActionsOIDC" {
			template = patch.Definitions[0].JSONPatches[0].ValueFrom.Template
		}
	}
	if template == "" {
		t.Fatal("no GitHub OIDC template")
	}
	env, err := cel.NewEnv(cel.Variable("claims", cel.MapType(cel.StringType, cel.DynType)), ext.Strings())
	if err != nil {
		t.Fatal(err)
	}
	for _, requireMain := range []bool{false, true} {
		rendered, err := execute(template, map[string]any{
			"githubActionsOIDCAudience":     "tuist-k8s-staging",
			"githubActionsOIDCEnvironments": []string{"server-k8s-staging"},
			"githubActionsOIDCRequireMain":  requireMain,
		})
		if err != nil {
			t.Fatal(err)
		}
		var file struct{ Content string }
		if err := yaml.Unmarshal([]byte(rendered), &file); err != nil {
			t.Fatal(err)
		}
		var config struct {
			JWT []struct {
				ClaimValidationRules []struct{ Expression string }
				ClaimMappings        struct {
					Username struct{ Expression string }
					Groups   struct{ Expression string }
				}
			}
		}
		if err := yaml.Unmarshal([]byte(file.Content), &config); err != nil {
			t.Fatal(err)
		}
		policy := config.JWT[0]
		for _, tc := range []struct {
			name, workflow, called, ref, environment, repository string
			wantWorkflow                                         string
			deny                                                 bool
		}{
			{name: "direct", workflow: "pulse-deployment.yml@refs/heads/main", wantWorkflow: "pulse-deployment.yml"},
			{name: "reusable", workflow: "server-production-deployment.yml@refs/heads/main", called: "server-deployment.yml@refs/heads/main", wantWorkflow: "server-deployment.yml"},
			{name: "unbound callee", workflow: "server-deployment.yml@refs/heads/main", called: "unbound.yml@refs/heads/main", wantWorkflow: "unbound.yml"},
			{name: "direct branch", workflow: "pulse-deployment.yml@refs/heads/feature", ref: "refs/heads/feature", wantWorkflow: "pulse-deployment.yml", deny: requireMain},
			{name: "callee branch", workflow: "server-deployment.yml@refs/heads/main", called: "unbound.yml@refs/heads/feature", wantWorkflow: "unbound.yml", deny: requireMain},
			// A branch containing @ fails closed to an unbound workflow name;
			// it cannot impersonate a privileged workflow embedded in the ref.
			{name: "role spoof in ref", workflow: "unbound.yml@refs/heads/fix/@server-deployment.yml@refs/heads/main", ref: "refs/heads/fix/@server-deployment.yml@refs/heads/main", wantWorkflow: "unbound.yml@refs", deny: requireMain},
			{name: "wrong environment", workflow: "pulse-deployment.yml@refs/heads/main", environment: "production", deny: true},
			{name: "wrong repository", workflow: "pulse-deployment.yml@refs/heads/main", repository: "123", deny: true},
		} {
			t.Run(tc.name+map[bool]string{false: "/staging", true: "/main-only"}[requireMain], func(t *testing.T) {
				claims := map[string]any{"repository_id": "129699403", "repository_owner_id": "38419084", "environment": "server-k8s-staging", "ref": "refs/heads/main", "workflow_ref": "tuist/tuist/.github/workflows/" + tc.workflow}
				if tc.called != "" {
					claims["job_workflow_ref"] = "tuist/tuist/.github/workflows/" + tc.called
				}
				if tc.ref != "" {
					claims["ref"] = tc.ref
				}
				if tc.environment != "" {
					claims["environment"] = tc.environment
				}
				if tc.repository != "" {
					claims["repository_id"] = tc.repository
				}
				eval := func(expression string) any {
					t.Helper()
					ast, issues := env.Compile(expression)
					if issues.Err() != nil {
						t.Fatal(issues.Err())
					}
					program, err := env.Program(ast)
					if err != nil {
						t.Fatal(err)
					}
					value, _, err := program.Eval(map[string]any{"claims": claims})
					if err != nil {
						t.Fatal(err)
					}
					return value.Value()
				}
				allowed := true
				for _, rule := range policy.ClaimValidationRules {
					allowed = eval(rule.Expression) == true && allowed
				}
				if allowed == tc.deny {
					t.Fatalf("allowed=%v, want deny=%v", allowed, tc.deny)
				}
				if !allowed {
					return
				}
				if got := eval(policy.ClaimMappings.Username.Expression); got != "github-actions:server-k8s-staging:"+tc.wantWorkflow {
					t.Fatalf("wrong username: %v", got)
				}
				// Evaluate the full group expression, then independently check the
				// role-bearing group without depending on CEL's list representation.
				eval(policy.ClaimMappings.Groups.Expression)
				if eval("("+policy.ClaimMappings.Groups.Expression+")[1] == 'github-actions:workflow:"+tc.wantWorkflow+"'") != true {
					t.Fatal("wrong workflow group")
				}
			})
		}
	}
}
