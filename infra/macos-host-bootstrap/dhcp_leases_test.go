package bootstrap

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

const testLeases = `{
	name=runner
	ip_address=192.168.64.3
	hw_address=1,3e:86:aa:ab:b4:e1
	lease=0x6b313b2e
}
{
	name=runner
	ip_address=192.168.64.2
	hw_address=1,aa:bb:cc:dd:ee:01
	lease=0x6b2f0000
}
{
	name=runner
	ip_address=192.168.64.3
	hw_address=1,fa:e0:cc:7a:41:d4
	lease=0x6b313000
}
`

// leaseResetHost stands in for the host: sudo runs its command, ps lists the
// processes in $PS_OUT, launchctl records its calls, has no bootpd loaded
// with $NO_BOOTPD and, with $REWRITE, has bootpd write an entry back when
// restarted, and pgrep finds a bootpd process with $BOOTPD_PROC.
func leaseResetHost(t *testing.T) (dir, lease, calls string) {
	t.Helper()
	dir = t.TempDir()
	bin := filepath.Join(dir, "bin")
	if err := os.Mkdir(bin, 0o755); err != nil {
		t.Fatal(err)
	}
	lease = filepath.Join(dir, "dhcpd_leases")
	calls = filepath.Join(dir, "launchctl.log")
	fakes := map[string]string{
		"sudo":  "#!/bin/sh\n[ \"$1\" = -n ] && shift\n[ $# -eq 0 ] || [ \"$1\" = true ] && exit 0\nexec \"$@\"\n",
		"ps":    "#!/bin/sh\nprintf '%s' \"$PS_OUT\"\n",
		"sleep": "#!/bin/sh\nexit 0\n",
		"pgrep": "#!/bin/sh\n[ -n \"$BOOTPD_PROC\" ]\n",
		"launchctl": "#!/bin/sh\necho \"$*\" >> " + shellQuote(calls) + "\n" +
			"case \"$1\" in\n" +
			"  print) [ -z \"$NO_BOOTPD\" ] ;;\n" +
			"  kickstart) [ -z \"$REWRITE\" ] || echo 'ip_address=192.168.64.3' > " + shellQuote(lease) + " ;;\n" +
			"esac\n",
	}
	for name, body := range fakes {
		if err := os.WriteFile(filepath.Join(bin, name), []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(lease, []byte(testLeases), 0o644); err != nil {
		t.Fatal(err)
	}
	return dir, lease, calls
}

func runLeaseReset(t *testing.T, shell, dir, lease string, env ...string) DHCPLeaseReset {
	t.Helper()
	cmd := exec.Command(shell, "-c", renderDHCPLeaseResetScript(lease))
	cmd.Env = append([]string{"PATH=" + filepath.Join(dir, "bin") + ":" + os.Getenv("PATH")}, env...)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("%s: %v\n%s", shell, err, out)
	}
	reset, err := parseDHCPLeaseReset(string(out))
	if err != nil {
		t.Fatal(err)
	}
	return reset
}

func TestDHCPLeaseResetRefusesWhileAVMRuns(t *testing.T) {
	for _, shell := range loginShells(t) {
		dir, lease, calls := leaseResetHost(t)
		reset := runLeaseReset(t, shell, dir, lease,
			"PS_OUT=tart             /usr/local/bin/tart run tuist-runner-9fff6a86 --no-graphics\nlaunchd          /sbin/launchd\n")
		if reset.State != DHCPLeasesVMsRunning || !strings.Contains(reset.Detail, "tuist-runner-9fff6a86") {
			t.Fatalf("%s: got %+v, want the running VM named", shell, reset)
		}
		if got, _ := os.ReadFile(lease); string(got) != testLeases {
			t.Fatalf("%s: the list changed while a VM ran", shell)
		}
		if _, err := os.Stat(calls); err == nil {
			t.Fatalf("%s: launchctl was called while a VM ran", shell)
		}
	}
}

func TestDHCPLeaseResetClearsTheListAndKeepsACopy(t *testing.T) {
	for _, shell := range loginShells(t) {
		dir, lease, calls := leaseResetHost(t)
		// A tart process that is not running a VM does not hold the reset.
		reset := runLeaseReset(t, shell, dir, lease, "PS_OUT=tart             /usr/local/bin/tart list\n")
		if reset.State != DHCPLeasesReset {
			t.Fatalf("%s: got %+v, want reset", shell, reset)
		}
		if reset.Detail != "3 entries, 1 duplicated" {
			t.Fatalf("%s: detail = %q", shell, reset.Detail)
		}
		if _, err := os.Stat(lease); !os.IsNotExist(err) {
			t.Fatalf("%s: the list is still there", shell)
		}
		if got, _ := os.ReadFile(reset.Backup); string(got) != testLeases {
			t.Fatalf("%s: backup %s does not hold the old list", shell, reset.Backup)
		}
		log, _ := os.ReadFile(calls)
		if !strings.Contains(string(log), "kickstart -k system/com.apple.bootpd") {
			t.Fatalf("%s: bootpd was not restarted:\n%s", shell, log)
		}
	}
}

func TestDHCPLeaseResetReportsAListBootpdWroteBack(t *testing.T) {
	for _, shell := range loginShells(t) {
		dir, lease, _ := leaseResetHost(t)
		reset := runLeaseReset(t, shell, dir, lease, "PS_OUT=", "REWRITE=1")
		if reset.State != DHCPLeasesRewritten || reset.Backup == "" {
			t.Fatalf("%s: got %+v, want rewritten with the backup named", shell, reset)
		}
	}
}

func TestDHCPLeaseResetClearsTheListWhenBootpdIsNotLoaded(t *testing.T) {
	for _, shell := range loginShells(t) {
		dir, lease, calls := leaseResetHost(t)
		reset := runLeaseReset(t, shell, dir, lease, "PS_OUT=", "NO_BOOTPD=1")
		if reset.State != DHCPLeasesReset {
			t.Fatalf("%s: got %+v, want reset", shell, reset)
		}
		if _, err := os.Stat(lease); !os.IsNotExist(err) {
			t.Fatalf("%s: the list is still there", shell)
		}
		if log, _ := os.ReadFile(calls); strings.Contains(string(log), "kickstart") {
			t.Fatalf("%s: kickstarted a bootpd launchd does not have loaded:\n%s", shell, log)
		}
	}
}

func TestDHCPLeaseResetRefusesABootpdLaunchdDoesNotKnow(t *testing.T) {
	for _, shell := range loginShells(t) {
		dir, lease, _ := leaseResetHost(t)
		reset := runLeaseReset(t, shell, dir, lease, "PS_OUT=", "NO_BOOTPD=1", "BOOTPD_PROC=1")
		if reset.State != DHCPLeasesNoBootpd {
			t.Fatalf("%s: got %+v, want no-bootpd", shell, reset)
		}
		if got, _ := os.ReadFile(lease); string(got) != testLeases {
			t.Fatalf("%s: the list changed under a bootpd that could not be restarted", shell)
		}
	}
}
