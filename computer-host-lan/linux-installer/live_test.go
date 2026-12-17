package main

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	tea "charm.land/bubbletea/v2"
	"charm.land/huh/v2"
)

const fixtureInspect = `{"schema_version":1,"operation":"inspect","mode":"read_only","checks":[{"id":"linux","status":"passed"},{"id":"python_3_10_plus","status":"passed"},{"id":"avahi_discovery","status":"passed"}],"python":{"selected_interpreter":"/usr/bin/python3.11","version_supported":true},"avahi":{"services_directory":"present","daemon_state":"active"},"installation":{"detected":true,"service_file":"present","power_dropin":"present","avahi_service_file":"absent","agent_service_state":"active","agent_service_enabled":"enabled"},"privileged_transaction_state":"unknown","identity_preserved":"not_verified","secrets_included":false}`

// Use explicit PC evidence for ordinary wizard fixtures. Keep fixtureInspect
// without the optional field for legacy and decoder contract tests.
func pcInspectionFixture() string {
	return strings.TrimSuffix(fixtureInspect, "}") + `,"hardware":{"board":"absent","wake_on_lan":"unknown","suspend":"unknown"}}`
}

const fixturePlan = `{"schema_version":1,"operation":"plan","mode":"read_only","changes":[{"path":"/opt/linux-host-agent/linux_host_agent.py","action":"replace"},{"path":"/etc/systemd/system/linux-host-agent.service","action":"replace"}],"selected_python":"/usr/bin/python3.11","power_option":"%s","wol_interface_requested":%s,"privileged_transaction_state":"unknown","runtime_verified":false,"changes_applied":false,"secrets_included":false}`

// Explicit test doubles, not the real system's launcher or service files.
func scriptClient(t *testing.T, source string) apiClient {
	t.Helper()
	path := filepath.Join(t.TempDir(), "api.sh")
	if err := os.WriteFile(path, []byte(source), 0o755); err != nil {
		t.Fatal(err)
	}
	client, err := newAPIClient(path)
	if err != nil {
		t.Fatal(err)
	}
	return client
}

func fixtureClient(t *testing.T) apiClient {
	t.Helper()
	// No systemctl, sudo, installation or network access. Arguments are
	// inspected in this fixture to check which options are sent to Python.
	source := `#!/bin/sh
case "$1" in
  inspect)
    cat <<'JSON'
` + pcInspectionFixture() + `
JSON
    ;;
  plan)
    shift
    power=preserve
    wol=false
    configure=false
    nic=''
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --enable-power) power=enable ;;
        --disable-power) power=disable ;;
        --wol-interface)
          wol=true
          shift
          [ "$1" = "enp1s0f0" ] || [ "$1" = "LAN0" ] || exit 2
          nic=$1
          ;;
        --configure-wol) configure=true ;;
        *) exit 2 ;;
      esac
      shift
    done
    if [ "$configure" = true ]; then
      [ "$wol" = true ] || exit 2
      printf '%s,"wol_policy":{"action":"configure","interface":"%s","mac":"02:11:22:33:44:55","backend":"nm","profile":"aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee","previous":"1","link_name":null,"link_text":null,"digest":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","capability":"unknown","connection_name":"Wired connection 1"}}\n' "$(printf '` + fixturePlan + `' "$power" "$wol" | sed 's/}$//')" "$nic"
    else
    printf '` + fixturePlan + `\n' "$power" "$wol"
    fi
    ;;
  *) exit 2 ;;
esac
`
	return scriptClient(t, source)
}

func TestLiveBackendInspectAndPlanAreActualTypedData(t *testing.T) {
	client := fixtureClient(t)
	info, err := client.inspect()
	if err != nil {
		t.Fatal(err)
	}
	if !info.Installation.Detected || info.Installation.AgentServiceEnabled != "enabled" ||
		info.Avahi.DaemonState != "active" || !strings.Contains(info.brief(), "Privileged transaction/recovery status: UNKNOWN") {
		t.Fatalf("real state not reflected, or protected state falsely claimed: %+v", info)
	}
	for _, test := range []struct {
		opt   planOptions
		power string
		wol   bool
	}{
		{planOptions{power: "keep"}, "preserve", false},
		{planOptions{power: "enabled"}, "enable", false},
		{planOptions{power: "disabled", wolNIC: "enp1s0f0"}, "disable", true},
	} {
		p, err := client.plan(test.opt)
		if err != nil {
			t.Fatal(err)
		}
		if p.PowerOption != test.power || p.WOLInterfaceRequested != test.wol ||
			p.ChangesApplied || p.RuntimeVerified || p.SecretsIncluded {
			t.Fatalf("unexpected plan result: %+v", p)
		}
	}
	if !strings.Contains(info.brief(), "Agent active: active; enabled: enabled") {
		t.Fatalf("service state lost: %s", info.brief())
	}
}

func TestInstallerHardwareObservationValidation(t *testing.T) {
	for _, tc := range []struct {
		name, hardware string
		valid          bool
		want           string
	}{
		{"legacy", "", true, "unknown (not reported)"},
		{"empty model", `{"board":"pi","model":"","wake_on_lan":"unsupported","suspend":"unsupported"}`, true, "Raspberry Pi"},
		{"pi", `{"board":"pi","model":"Synthetic Pi","wake_on_lan":"unsupported","suspend":"unsupported"}`, true, "Raspberry Pi"},
		{"absent", `{"board":"absent","wake_on_lan":"unknown","suspend":"unknown"}`, true, "no device-tree evidence"},
		{"non-pi", `{"board":"non_pi","wake_on_lan":"unknown","suspend":"unknown"}`, true, "non-Pi device tree"},
		{"unknown", `{"board":"unknown","wake_on_lan":"unknown","suspend":"unknown"}`, true, "inconclusive"},
		{"bad board", `{"board":"arm64","wake_on_lan":"unknown","suspend":"unknown"}`, false, ""},
		{"contradictory Pi", `{"board":"pi","wake_on_lan":"unknown","suspend":"unsupported"}`, false, ""},
		{"unsupported PC claim", `{"board":"non_pi","wake_on_lan":"unsupported","suspend":"unknown"}`, false, ""},
		{"positive claim", `{"board":"absent","wake_on_lan":"supported","suspend":"unknown"}`, false, ""},
		{"missing capability", `{"board":"pi","wake_on_lan":"unsupported"}`, false, ""},
		{"control", `{"board":"pi","model":"bad\nlabel","wake_on_lan":"unsupported","suspend":"unsupported"}`, false, ""},
		{"Unicode", `{"board":"pi","model":"Pi é","wake_on_lan":"unsupported","suspend":"unsupported"}`, false, ""},
		{"untrimmed", `{"board":"pi","model":" Pi","wake_on_lan":"unsupported","suspend":"unsupported"}`, false, ""},
		{"oversize", `{"board":"pi","model":"` + strings.Repeat("x", 256) + `","wake_on_lan":"unsupported","suspend":"unsupported"}`, false, ""},
		{"unknown member", `{"board":"pi","wake_on_lan":"unsupported","suspend":"unsupported","extra":true}`, false, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			payload := fixtureInspect
			if tc.hardware != "" {
				payload = strings.TrimSuffix(payload, "}") + `,"hardware":` + tc.hardware + "}"
			}
			client := scriptClient(t, "#!/bin/sh\ncat <<'JSON'\n"+payload+"\nJSON\n")
			info, err := client.inspect()
			if (err == nil) != tc.valid {
				t.Fatalf("unexpected validation result: %v", err)
			}
			if tc.valid && !strings.Contains(info.brief(), tc.want) {
				t.Fatalf("observation missing from read-only inspection: %s", info.brief())
			}
			if tc.name == "empty model" && strings.Contains(info.brief(), "Reported model:") {
				t.Fatal("empty model must be treated as an omitted display label")
			}
		})
	}
}

func TestLivePreviewUsesRealBackendWithoutTTY(t *testing.T) {
	client := fixtureClient(t)
	var result bytes.Buffer
	if err := runLive(true, false, client.executable, strings.NewReader(""), &result); err != nil {
		t.Fatal(err)
	}
	body := result.String()
	for _, want := range []string{"REAL HOST", "existing installation", "Power setting: preserve",
		"replace: /opt/linux-host-agent/linux_host_agent.py",
		"No runtime check", "Privileged transaction/recovery status: UNKNOWN"} {
		if !strings.Contains(body, want) {
			t.Errorf("live preview omitted %q: %s", want, body)
		}
	}
	if strings.Contains(body, "DEMO ONLY") || strings.Contains(body, "\x1b") {
		t.Fatalf("live preview included simulated or ANSI output: %s", body)
	}
}

func TestLiveAccessibleModeAndBack(t *testing.T) {
	client := fixtureClient(t)
	var result bytes.Buffer
	// Change the default power selection, go back, restore preserve;
	// leave WOL unchanged, review, finish.
	input := "s\nback\ns\nk\nk\ny\n"
	if err := runLive(true, true, client.executable, strings.NewReader(""), &result); err != nil {
		t.Fatal(err)
	}
	result.Reset()
	if err := runLive(false, true, client.executable, strings.NewReader(input), &result); err != nil {
		t.Fatal(err)
	}
	body := result.String()
	for _, want := range []string{"SETUP PREVIEW (PLAIN TEXT)", "Power control: Keep power control enabled", "SETUP PREVIEW COMPLETE"} {
		if !strings.Contains(body, want) {
			t.Errorf("accessible output missing %q: %s", want, body)
		}
	}
	if strings.Contains(body, "\x1b") || strings.Contains(body, "DEMO ONLY") {
		t.Fatalf("unexpected ANSI or demo output: %q", body)
	}
}

func TestLiveMissingBackendAndInvalidNamesFailClosed(t *testing.T) {
	if _, err := newAPIClient(filepath.Join(t.TempDir(), "missing")); err == nil {
		t.Fatal("missing API was silently accepted")
	}
	for _, name := range []string{"", ".", "..", "foo/bar", "lo;rm", "very-long-interface-name"} {
		if validNICName(name) == nil {
			t.Errorf("should reject NIC %q", name)
		}
	}
	if validNICName("enp1s0f0") != nil {
		t.Fatal("valid NIC refused")
	}
	client := fixtureClient(t)
	_, err := client.plan(planOptions{power: "enabled", wolNIC: "foo/bar"})
	if err == nil || !strings.Contains(err.Error(), "invalid_argument") {
		t.Fatalf("invalid NIC did not fail closed: %v", err)
	}
}

func TestLiveBackendRejectsUnknownFieldsOrUnexpectedChanges(t *testing.T) {
	for _, change := range []struct {
		name    string
		inspect string
		plan    string
	}{
		{"secret-tag", strings.Replace(fixtureInspect, `"secrets_included":false`, `"secrets_included":true`, 1), ""},
		{"unknown-inspect", strings.Replace(fixtureInspect, `"schema_version":1`, `"unexpected_private_token":"should-never-be-printed","schema_version":1`, 1), ""},
		{"unexpected-file", "", strings.Replace(fmt.Sprintf(fixturePlan, "preserve", "false"), "/opt/linux-host-agent/linux_host_agent.py", "/var/lib/linux-host-agent/control-token", 1)},
		{"claims-apply", "", strings.Replace(fmt.Sprintf(fixturePlan, "preserve", "false"), `"changes_applied":false`, `"changes_applied":true`, 1)},
		{"wrong-schema", "", strings.Replace(fmt.Sprintf(fixturePlan, "preserve", "false"), `"schema_version":1`, `"schema_version":2`, 1)},
	} {
		t.Run(change.name, func(t *testing.T) {
			reply := change.plan
			op := "plan"
			if change.inspect != "" {
				reply = change.inspect
				op = "inspect"
			}
			client := scriptClient(t, "#!/bin/sh\nif [ \"$1\" != \""+op+"\" ]; then exit 2; fi\ncat <<'JSON'\n"+reply+"\nJSON\n")
			var err error
			if op == "plan" {
				_, err = client.plan(planOptions{power: "keep"})
			} else {
				_, err = client.inspect()
			}
			if err == nil || !strings.Contains(err.Error(), "invalid_response") {
				t.Fatalf("unsafe backend %s accepted: %v", change.name, err)
			}
			if strings.Contains(err.Error(), "should-never-be-printed") || strings.Contains(err.Error(), "control-token") {
				t.Fatalf("backend leaked sensitive text: %v", err)
			}
		})
	}
}

func TestLiveBackendReportsOnlyAllowlistedErrorCodes(t *testing.T) {
	for _, input := range []string{
		`{"schema_version":1,"operation":"plan","mode":"read_only","error":{"code":"unsafe_managed_path"}}`,
		`SHOULD_NOT_LEAK_CONTROL_TOKEN=private`,
		`{"schema_version":1,"operation":"plan","mode":"read_only","error":{"code":"send_secret"}}`,
	} {
		client := scriptClient(t, "#!/bin/sh\ncat <<'JSON' >&2\n"+input+"\nJSON\nexit 2\n")
		_, err := client.plan(planOptions{power: "keep"})
		if err == nil {
			t.Fatal("backend unexpectedly accepted failure")
		}
		if strings.Contains(err.Error(), "SHOULD_NOT_LEAK") || strings.Contains(err.Error(), "send_secret") {
			t.Fatalf("raw backend error escaped: %v", err)
		}
	}
}

func TestLiveReviewDescriptionInvalidatesWhenSelectionChanges(t *testing.T) {
	client := fixtureClient(t)
	ins, err := client.inspect()
	if err != nil {
		t.Fatal(err)
	}
	s := liveSelection{api: client, inspection: ins, hubChoice: "skip", powerChoice: "keep", wolChoice: "keep"}
	s.recordHubChoice("skip")
	form := liveForm(&s).WithWidth(110).WithHeight(40)
	// Welcome (1), hub (1), power choices (2): four NextField
	// events reach Review with the optional fields hidden.
	for i := 0; i < 4; i++ {
		deliverFormMessage(t, form, huh.NextField())
	}
	initial := form.View()
	if !strings.Contains(initial, "Power control: Keep power control enabled") {
		t.Fatalf("initial live Review was not rendered: %s", initial)
	}
	s.powerChoice = "disabled"
	deliverFormMessage(t, form, tea.WindowSizeMsg{Width: 110, Height: 40})
	if current := form.View(); !strings.Contains(current, "Power control: Monitoring only (power control off)") ||
		strings.Contains(current, "Power control: Keep power control enabled") {
		t.Fatalf("live Review cached outdated plan after changing power: %s", current)
	}
}

func TestLiveDoesNotAcceptUnknownOrMutatingOperations(t *testing.T) {
	client := fixtureClient(t)
	if _, err := client.call("install"); err == nil {
		t.Fatal("a mutating backend verb was accepted")
	}
}

func TestLiveReviewPlanCacheConcurrentDescriptionAndValidation(t *testing.T) {
	// Huh runs DescriptionFunc as a background command and may run Validate
	// on the UI goroutine before the first subprocess completes. This test
	// intentionally overlaps 32 lookups and must pass under go test -race.
	dir := t.TempDir()
	counter := filepath.Join(dir, "plan-calls")
	payload := fmt.Sprintf(fixturePlan, "preserve", "false")
	script := "#!/bin/sh\n" +
		"if [ \"$1\" != \"plan\" ]; then exit 2; fi\n" +
		"printf x >> " + counter + "\n" +
		"sleep 0.1\n" +
		"cat <<'JSON'\n" + payload + "\nJSON\n"
	client := scriptClient(t, script)
	s := liveSelection{api: client, powerChoice: "keep", wolChoice: "keep"}
	s.inspection.Python.SelectedInterpreter = "/usr/bin/python3.11"
	const readers = 32
	var wg sync.WaitGroup
	start := make(chan struct{})
	failures := make(chan error, readers)
	for i := 0; i < readers; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			<-start
			if i%2 == 0 {
				// DescriptionFunc path: preview() -> currentPlan().
				if !strings.Contains(s.preview(), "Power control: Monitoring only (power control off)") {
					failures <- fmt.Errorf("preview failed for reader %d", i)
				}
			} else {
				// Validate path: currentPlan() returns a complete local value.
				plan, err := s.currentPlan()
				if err != nil || plan.SelectedPython != "/usr/bin/python3.11" {
					failures <- fmt.Errorf("concurrent plan failed for reader %d: %v", i, err)
				}
			}
		}(i)
	}
	close(start)
	wg.Wait()
	close(failures)
	for failure := range failures {
		t.Error(failure)
	}
	b, err := os.ReadFile(counter)
	if err != nil {
		t.Fatal(err)
	}
	if string(b) != "x" {
		t.Fatalf("expected one backend plan execution, got %d", len(b))
	}
}

func TestLiveAccessiblePreservesCaseSensitiveNIC(t *testing.T) {
	client := fixtureClient(t) // Accepts LAN0; explicitly rejects lan0.
	var out bytes.Buffer
	// Use an uppercase interface spelling that a udev .link rule may create.
	if err := runLive(false, true, client.executable, strings.NewReader("s\nk\np\nLAN0\ny\n"), &out); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "SETUP PREVIEW COMPLETE") {
		t.Fatalf("case-sensitive NIC was changed/rejected: %s", out.String())
	}
}

func TestLiveRejectsGroupWritableAndSymlinkLaunchers(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "api.sh")
	if err := os.WriteFile(path, []byte("#!/bin/sh\nexit 2\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	// os.WriteFile permissions are masked by the process umask.
	if err := os.Chmod(path, 0o775); err != nil {
		t.Fatal(err)
	}
	if _, err := newAPIClient(path); err == nil {
		t.Fatal("group-writable launcher accepted")
	}
	if err := os.Chmod(path, 0o757); err != nil {
		t.Fatal(err)
	}
	if _, err := newAPIClient(path); err == nil {
		t.Fatal("world-writable launcher accepted")
	}
	if err := os.Chmod(path, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := newAPIClient(path); err != nil {
		t.Fatalf("owner-writable launcher rejected: %v", err)
	}
	link := filepath.Join(dir, "api-symlink")
	if err := os.Symlink(path, link); err != nil {
		t.Fatal(err)
	}
	if _, err := newAPIClient(link); err == nil {
		t.Fatal("symlink launcher accepted")
	}
	if _, err := newAPIClient(""); err == nil {
		t.Fatal("live mode without explicit -api accepted")
	}
}

func TestLiveWaitDelayBoundsInheritedPipes(t *testing.T) {
	// A detached child inheriting stdout/stderr must not hold the parent
	// forever after the API launcher has exited.
	client := scriptClient(t, "#!/bin/sh\nsleep 5 &\nexit 0\n")
	start := time.Now()
	_, err := client.call("inspect")
	if err == nil || time.Since(start) > 4*time.Second {
		t.Fatalf("inherited pipe was not bounded: err=%v, duration=%s", err, time.Since(start))
	}
}

func TestLiveNICInputAcceptsTypedCharactersAndValidation(t *testing.T) {
	// The full-screen journey is exercised separately under a PTY. This
	// isolates Huh's text input and checks the exact value that Blur validates
	// without executing its repeating cursor-blink timer commands.
	name := ""
	input := huh.NewInput().Validate(validateNICInput).Value(&name)
	input.WithWidth(90)
	input.Focus() // Ignore asynchronous cursor blink commands.
	for _, ch := range "enp1s0f0" {
		input.Update(tea.KeyPressMsg{Code: ch, Text: string(ch)})
	}
	input.Blur()
	if name != "enp1s0f0" || input.Error() != nil {
		t.Fatalf("typed NIC failed Huh input validation: value=%q err=%v", name, input.Error())
	}
}

func TestLiveNICInputDisplaysUsefulValidationErrors(t *testing.T) {
	name := ""
	input := huh.NewInput().Validate(validateNICInput).Value(&name)
	input.WithWidth(90)
	input.Focus()
	input.Blur()
	err := input.Error()
	if err == nil || !strings.Contains(err.Error(), "interface name") ||
		!strings.Contains(err.Error(), "1–15") ||
		strings.Contains(err.Error(), "read-only backend: invalid_argument") {
		t.Fatalf("unexpected empty-NIC validation: %v", err)
	}
}

// Only the separately invoked PTY fixture runs this test. It exercises the
// actual live form with a deterministic physical-NIC suggestion.
func TestFreshWOLPreviewPTY(t *testing.T) {
	path := os.Getenv("COMPUTER_HOST_FRESH_WOL_PTY_API")
	if path == "" {
		t.Skip("fresh WOL PTY fixture only")
	}
	api, err := newAPIClient(path)
	if err != nil {
		t.Fatal(err)
	}
	info, err := api.inspect()
	if err != nil || info.Installation.Detected {
		t.Fatalf("Expected fresh fixture: %+v (%v)", info, err)
	}
	s := newLiveSelectionWithNIC(api, info, discoverHubs(), func(string) string { return "LAN0" })
	if s.wolChoice != "configure" {
		t.Fatal("Fresh wired computer did not preselect Configure")
	}
	if err := runLiveInteractiveSelection(os.Stdout, s); err != nil {
		t.Fatal(err)
	}
}

func TestFreshWiredDefaultRespectsHardwareEvidence(t *testing.T) {
	for _, tc := range []struct {
		name, board, want string
	}{
		{"absent", "absent", "configure"},
		{"non-Pi", "non_pi", "configure"},
		{"Pi", "pi", "keep"},
		{"unknown", "unknown", "keep"},
		{"legacy missing", "", "keep"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			api := fixtureClient(t)
			info, err := api.inspect()
			if err != nil {
				t.Fatal(err)
			}
			info.Installation.Detected = false
			info.Installation.PowerDropin = "absent"
			info.Hardware = nil
			if tc.board != "" {
				capability := "unknown"
				if tc.board == "pi" {
					capability = "unsupported"
				}
				info.Hardware = &installerHardware{Board: tc.board, WakeOnLAN: capability, Suspend: capability}
			}
			s := newLiveSelectionWithNIC(api, info, nil, func(string) string { return "LAN0" })
			if s.wolChoice != tc.want || s.powerChoice != "keep" {
				t.Fatalf("unexpected defaults: WOL=%s power=%s", s.wolChoice, s.powerChoice)
			}
			plan, err := s.currentPlan()
			if err != nil || plan.WOLInterfaceRequested != (tc.want == "configure") || plan.WOLPreviewSkipped {
				t.Fatalf("default review did not produce the expected plan: %+v (%v)", plan, err)
			}
			for _, existing := range []bool{false, true} {
				if defaultWOLChoice(existing, "", info.Hardware) != "keep" || (existing && defaultWOLChoice(existing, "LAN0", info.Hardware) != "keep") {
					t.Fatal("unwired or existing setup must keep WOL")
				}
			}
		})
	}
}

func TestFreshWizardFallsBackOnlyOnWOLPreviewFailure(t *testing.T) {
	for _, code := range []string{"wol_preview_unavailable", "prerequisite_missing", "wol_hardware_unavailable"} {
		t.Run(code, func(t *testing.T) {
			source := `#!/bin/sh
case "$1" in
inspect)
cat <<'JSON'
` + fixtureInspect + `
JSON
;;
plan)
shift
if [ "$#" -gt 0 ]; then
printf '{"schema_version":1,"operation":"plan","mode":"read_only","error":{"code":"%s"}}\n' '` + code + `' >&2
exit 2
fi
printf '` + fixturePlan + `\n' preserve false
;;
*) exit 2 ;;
esac
`
			api := scriptClient(t, source)
			info, err := api.inspect()
			if err != nil {
				t.Fatal(err)
			}
			info.Installation.Detected = false
			info.Hardware = &installerHardware{Board: "absent", WakeOnLAN: "unknown", Suspend: "unknown"}
			s := newLiveSelectionWithNIC(api, info, nil, func(string) string { return "LAN0" })
			plan, err := s.currentPlan()
			if code != "wol_preview_unavailable" {
				if err == nil {
					t.Fatal("Unrelated prerequisite error was suppressed")
				}
				return
			}
			if err != nil || !plan.WOLPreviewSkipped || plan.WOLInterfaceRequested || plan.WOLPolicy != nil {
				t.Fatalf("No safe fallback: %+v (%v)", plan, err)
			}
			if !strings.Contains(s.installPreview(), "network policy could not be safely checked") {
				t.Fatal("Fallback was not disclosed in review")
			}
			req, err := approvedRootRequest(s)
			if err != nil || req.WOLInterface != nil || req.WOLPlanDigest != "" {
				t.Fatalf("Fallback authorized WOL: %+v (%v)", req, err)
			}
			s = &liveSelection{api: api, inspection: info, powerChoice: "keep", wolChoice: "configure", wolNIC: "LAN0"}
			if _, err := s.currentPlan(); err == nil {
				t.Fatal("Strict request silently downgraded")
			}
		})
	}
}

func TestBundledAPIUsesShellButExternalAPIKeepsDirectExecution(t *testing.T) {
	// Deliberately invalid shebang: direct execution fails, while the
	// known POSIX script body can be read by /bin/sh. Native noexec
	// filesystem testing is a separate qualification gate.
	path := filepath.Join(t.TempDir(), "bundled script.sh")
	source := "#!/nonexistent/interpreter\nprintf '%s' 'ok'\n"
	if err := os.WriteFile(path, []byte(source), 0o700); err != nil {
		t.Fatal(err)
	}
	external, err := newAPIClient(path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := external.call("inspect"); err == nil {
		t.Fatal("external backend unexpectedly executed through a shell")
	}
	bundled, err := newReadOnlyAPIClient(path, true)
	if err != nil {
		t.Fatal(err)
	}
	got, err := bundled.call("inspect")
	if err != nil || string(got) != "ok" {
		t.Fatalf("bundled shell backend failed: %q, %v", got, err)
	}
}

func TestHardwareAwareAccessibleSetupAndBack(t *testing.T) {
	for _, board := range []string{"absent", "non_pi", "pi", "unknown", ""} {
		t.Run(board, func(t *testing.T) {
			api := fixtureClient(t)
			info, err := api.inspect()
			if err != nil {
				t.Fatal(err)
			}
			info.Installation.Detected = false
			info.Installation.PowerDropin = "absent"
			info.Hardware = nil
			if board != "" {
				capability := "unknown"
				if board == "pi" {
					capability = "unsupported"
				}
				info.Hardware = &installerHardware{Board: board, WakeOnLAN: capability, Suspend: capability}
			}
			allowed := board == "absent" || board == "non_pi"
			s := newLiveSelectionWithNIC(api, info, nil, func(string) string {
				if !allowed {
					t.Fatal("unavailable WOL must not suggest a NIC")
				}
				return "LAN0"
			})
			input := "s\nk\nback\ny\nINSTALL\nnext-line\n"
			if allowed {
				input = "s\ny\nk\nback\nk\nINSTALL\nnext-line\n"
			}
			reader := strings.NewReader(input)
			var out bytes.Buffer
			called := false
			err = runLiveAccessibleSelection(reader, &out, s, true, func(s *liveSelection) error {
				called = true
				req, err := approvedRootRequest(s)
				if err != nil || req.Power != "enable" || req.WOLInterface != nil || req.WOLPlanDigest != "" {
					t.Fatalf("unexpected request: %+v (%v)", req, err)
				}
				return nil
			})
			if err != nil || !called || reader.Len() != len("next-line\n") {
				t.Fatalf("setup failed or consumed later input: %v\n%s", err, out.String())
			}
			if strings.Contains(out.String(), "[c] configure") != allowed ||
				strings.Contains(out.String(), "[p] pin interface") != allowed ||
				strings.Contains(out.String(), "Shutdown is one-way") != (board == "pi") {
				t.Fatal(out.String())
			}
			if !allowed && (!strings.Contains(out.String(), info.Hardware.wolUnavailable()) ||
				!strings.Contains(out.String(), info.Hardware.powerWarning())) {
				t.Fatal("review did not disclose preserved WOL settings and shutdown risk")
			}
		})
	}
}

func hardwareFixture(board string) *installerHardware {
	if board == "" {
		return nil
	}
	capability := "unknown"
	if board == "pi" {
		capability = "unsupported"
	}
	return &installerHardware{Board: board, WakeOnLAN: capability, Suspend: capability}
}

// Independent expected warning phrases, not computed from the policy under test.
func hardwareWarningCases() []struct {
	board, power, dropin, warning string
} {
	return []struct {
		board, power, dropin, warning string
	}{
		{"pi", "enabled", "absent", "Shutdown is one-way:"},
		{"pi", "keep", "present", "Shutdown is one-way:"},
		{"pi", "keep", "absent", ""},
		{"pi", "disabled", "present", ""},
		{"unknown", "enabled", "absent", "Wake and suspend are not confirmed."},
		{"unknown", "keep", "present", "Wake and suspend are not confirmed."},
		{"", "enabled", "absent", "Wake and suspend are not confirmed."},
		{"", "keep", "present", "Wake and suspend are not confirmed."},
		{"unknown", "keep", "absent", ""},
		{"", "disabled", "present", ""},
		{"absent", "enabled", "absent", ""},
		{"non_pi", "keep", "present", ""},
	}
}
