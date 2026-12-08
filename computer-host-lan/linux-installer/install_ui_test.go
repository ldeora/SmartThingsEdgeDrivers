package main

import (
	"bytes"
	"strings"
	"testing"
)

func TestInstallerReviewProducesVersionedRootRequest(t *testing.T) {
	client := fixtureClient(t)
	info, err := client.inspect()
	if err != nil {
		t.Fatal(err)
	}
	s := newLiveSelection(client, info, nil)
	s.hubChoice = "skip"
	s.recordHubChoice("skip")
	request, err := approvedRootRequest(s)
	if err != nil {
		t.Fatal(err)
	}
	if request.Action != "upgrade" || request.Power != "preserve" ||
		request.WOLInterface != nil || request.SchemaVersion != 1 {
		t.Fatalf("Unexpected upgrade request: %+v", request)
	}
	s.powerChoice = "disabled"
	s.wolChoice = "pin"
	s.wolNIC = "LAN0"
	request, err = approvedRootRequest(s)
	if err != nil || request.Power != "disable" || *request.WOLInterface != "LAN0" {
		t.Fatalf("Choice lost: %+v, %v", request, err)
	}
	if strings.Contains(s.installPreview(), "Preview only —") {
		t.Fatal("actual installer must not claim it will make no changes")
	}
}

func TestAccessibleInstallationRequiresLiteralInstallConfirmation(t *testing.T) {
	client := fixtureClient(t)
	info, err := client.inspect()
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name  string
		input string
		run   bool
	}{
		{"approved", "k\nk\nINSTALL\n", true},
		{"unterminated", "k\nk\nINSTALL", false},
		{"typed ahead", "k\nk\nINSTALL\nnext-line\n", true},
		{"declined", "k\nk\ny\nquit\n", false},
		{"cancelled", "quit\n", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var output bytes.Buffer
			called := false
			reader := strings.NewReader(tc.input)
			err := runLiveAccessibleWithHubsMode(
				reader, &output, client, info, nil, true,
				func(s *liveSelection) error {
					if tc.name == "typed ahead" && reader.Len() != len("next-line\n") {
						t.Fatal("Installation consumed input before elevation")
					}
					called = true
					request, err := approvedRootRequest(s)
					if err != nil || request.Action != "upgrade" {
						t.Fatalf("Unexpected approved request %+v: %v", request, err)
					}
					return nil
				})
			if err != nil {
				t.Fatal(err)
			}
			if called != tc.run {
				t.Fatalf("Confirmation bypassed: called=%v, expected=%v; output=%s",
					called, tc.run, output.String())
			}
			if !strings.Contains(output.String(), "Type INSTALL") {
				if tc.name != "cancelled" {
					t.Fatal("No explicit install confirmation prompt")
				}
			}
		})
	}
}

func TestInstallWithoutCompatibleInterpreterBlockedBeforePrivilege(t *testing.T) {
	client := fixtureClient(t)
	info, err := client.inspect()
	if err != nil {
		t.Fatal(err)
	}
	info.Python.VersionSupported = false
	s := newLiveSelection(client, info, nil)
	if _, err := approvedRootRequest(s); err == nil {
		t.Fatal("Unsupported Python could reach privileged execution")
	}
}

func TestInstallationReviewAndCompletionWarnAboutDiscoveryAndFirewall(t *testing.T) {
	client := fixtureClient(t)
	info, err := client.inspect()
	if err != nil {
		t.Fatal(err)
	}
	s := newLiveSelection(client, info, nil)
	s.hubChoice = "skip"
	s.recordHubChoice("skip")
	s.firewalldActive = true
	for i := range s.inspection.Checks {
		if s.inspection.Checks[i].ID == "avahi_discovery" {
			s.inspection.Checks[i].Status = "warning"
		}
	}
	review := s.installPreview()
	for _, phrase := range []string{
		"WARNING: Avahi discovery is not confirmed",
		"WARNING: firewalld is active",
		"TCP 8765 may be blocked",
		"systemctl is-active avahi-daemon.service",
		"avahi-browse -rt _computerhost._tcp",
		"If Avahi was installed later, rerun the verified installer",
		"use your configured agent port if different",
		"firewall-cmd --get-active-zones",
		"firewall-cmd --zone=ZONE --list-all",
		"replace ZONE with the hub-facing zone",
		"only from the trusted hub",
		"local mDNS (UDP 5353)",
		"Do not disable the firewall",
	} {
		if !strings.Contains(review, phrase) {
			t.Errorf("Review missing warning %q: %s", phrase, review)
		}
	}
	var completion bytes.Buffer
	s.showNetworkWarnings(&completion)
	for _, warning := range s.networkWarnings(true) {
		if !strings.Contains(completion.String(), warning) {
			t.Fatalf("Completion hid network warning %q: %s", warning, completion.String())
		}
	}
	for _, phrase := range []string{
		"Avahi discovery is not confirmed",
		"systemctl is-active avahi-daemon.service",
		"avahi-browse -rt _computerhost._tcp",
		"firewall-cmd --get-active-zones",
		"firewall-cmd --zone=ZONE --list-all",
		"If Avahi was installed later, rerun the verified installer",
	} {
		if !strings.Contains(completion.String(), phrase) {
			t.Fatalf("Completion missing %q: %s", phrase, completion.String())
		}
	}
	if !strings.Contains(review, "before installing the agent.\n") ||
		!strings.Contains(completion.String(), "Now check the advertisement:\n") ||
		strings.Contains(completion.String(), "before installing the agent") {
		t.Fatal("Avahi instructions must reflect the current installation phase")
	}
	for _, completed := range []bool{false, true} {
		for _, warning := range s.networkWarnings(completed) {
			for _, line := range strings.Split(warning, "\n") {
				if len(line) > 80 {
					t.Fatalf("Network warning line exceeds 80 characters: %q", line)
				}
			}
		}
	}
	for _, command := range []string{"--add-port", "--add-rich-rule", "--permanent", "--reload", "systemctl stop", "systemctl disable"} {
		if strings.Contains(review, command) || strings.Contains(completion.String(), command) {
			t.Fatalf("Wizard should not suggest firewall mutations: %q", command)
		}
	}
	s.firewalldActive = false
	for i := range s.inspection.Checks {
		if s.inspection.Checks[i].ID == "avahi_discovery" {
			s.inspection.Checks[i].Status = "passed"
		}
	}
	if warnings := s.networkWarnings(false); len(warnings) != 0 {
		t.Fatalf("No negative Avahi or positive firewalld observation: %+v", warnings)
	}
}

func TestNetworkWarningsRespectIndependentObservations(t *testing.T) {
	for _, status := range []string{"", "warning", "not_verified", "passed"} {
		for _, active := range []bool{false, true} {
			s := &liveSelection{firewalldActive: active}
			if status != "" {
				s.inspection.Checks = []apiCheck{{ID: "avahi_discovery", Status: status}}
			}
			text := strings.Join(s.networkWarnings(false), "\n")
			if strings.Contains(text, "avahi-browse -rt _computerhost._tcp") != (status != "passed") {
				t.Fatalf("Wrong Avahi advice for %q: %s", status, text)
			}
			if strings.Contains(text, "firewall-cmd --get-active-zones") != active {
				t.Fatalf("Wrong firewall advice for active=%t: %s", active, text)
			}
		}
	}
}

func TestPrivilegedActionRejectsUnconfirmedSettings(t *testing.T) {
	cases := []privilegedRequest{
		{SchemaVersion: 0, Action: "install", Power: "preserve"},
		{SchemaVersion: 1, Action: "status", Power: "enable"},
		{SchemaVersion: 1, Action: "install", Power: ""},
		{SchemaVersion: 1, Action: "reveal_power_key"},
	}
	for _, request := range cases {
		if request.validate() == nil {
			t.Fatalf("Unexpected privileged action accepted: %+v", request)
		}
	}
}

func TestUninstallRequiresSubmittedLiteralConfirmation(t *testing.T) {
	for _, input := range []string{"", "UNINSTALL", "INSTALL\n", "yes\n", "uninstall\n", "UNINSTALL\n"} {
		var out bytes.Buffer
		calls := 0
		err := confirmUninstall(strings.NewReader(input), &out, func(req privilegedRequest) (privilegedResult, error) {
			calls++
			if req.SchemaVersion != 2 || req.Action != "uninstall" || req.Power != "" || req.WOLInterface != nil {
				t.Fatalf("Unexpected uninstall request: %+v", req)
			}
			return privilegedResult{Status: "uninstalled", IdentityPreserved: "verified"}, nil
		})
		if err != nil {
			t.Fatal(err)
		}
		want := 0
		if input == "UNINSTALL\n" {
			want = 1
		}
		if calls != want {
			t.Fatalf("Confirmation %q invoked authorization %d times", input, calls)
		}
		for _, phrase := range []string{"control key", "recovery snapshots", "Wake-on-LAN", "SmartThings device will go offline", "not a full purge"} {
			if !strings.Contains(out.String(), phrase) {
				t.Fatalf("Review missing %q", phrase)
			}
		}
	}
}

func TestUninstallCleanupAndRollbackMessages(t *testing.T) {
	var out bytes.Buffer
	err := confirmUninstall(strings.NewReader("UNINSTALL\n"), &out, func(req privilegedRequest) (privilegedResult, error) {
		return privilegedResult{Status: "uninstalled_cleanup_required", IdentityPreserved: "not_verified"}, nil
	})
	if err != nil || !strings.Contains(out.String(), "-recover") {
		t.Fatalf("Missing cleanup instruction: %s (%v)", out.String(), err)
	}
	out.Reset()
	showRecoveryOutcome(&out, privilegedResult{RecoveryStatus: "rolled_back", RecoveryOperation: "uninstall"})
	if !strings.Contains(out.String(), "uninstall was undone") || !strings.Contains(out.String(), "-uninstall again") {
		t.Fatal(out.String())
	}
	out.Reset()
	showRecoveryOutcome(&out, privilegedResult{RecoveryStatus: "cleaned", RecoveryOperation: "uninstall"})
	if !strings.Contains(out.String(), "No uninstall or installation was resumed") {
		t.Fatal(out.String())
	}
}

func TestWOLReviewWarningSurvivesRecoveryReply(t *testing.T) {
	reply, err := validatedPrivilegedReply([]byte(`{"schema_version":1,"status":"passed","operation":"recover","recovery_status":"rolled_back","wol_review_required":true,"secrets_included":false}`), "recover")
	if err != nil || !reply.WOLReviewRequired {
		t.Fatalf("Missing WOL review warning: %+v (%v)", reply, err)
	}
	var out bytes.Buffer
	showRecoveryOutcome(&out, reply)
	if !strings.Contains(out.String(), "Wake-on-LAN setting needs a manual check") {
		t.Fatal(out.String())
	}
	reply, err = validatedPrivilegedReply([]byte(`{"schema_version":1,"status":"error","error_code":"rolled_back","wol_review_required":true,"secrets_included":false}`), "upgrade")
	if err != nil || !reply.WOLReviewRequired || !strings.Contains(userFacingPrivilegeFailure(reply).Error(), "previous agent files and service state were restored") {
		t.Fatalf("Missing rollback warning: %+v (%v)", reply, err)
	}
	if _, err := validatedPrivilegedReply([]byte(`{"schema_version":1,"status":"passed","operation":"status","wol_review_required":true,"secrets_included":false}`), "status"); err == nil {
		t.Fatal("Accepted unrelated WOL warning on status")
	}
}

func TestConfirmationDoesNotConsumeTypedAheadInput(t *testing.T) {
	for _, word := range []string{"INSTALL", "UNINSTALL", "RECOVER"} {
		reader := strings.NewReader(word + "\nnext-line\n")
		line, err := readConfirmationLine(reader)
		if err != nil || line != word {
			t.Fatalf("Confirmation: %q %v", line, err)
		}
		if reader.Len() != len("next-line\n") {
			t.Fatal("Confirmation consumed input intended for the next prompt")
		}
	}
	reader := strings.NewReader("UNINSTALL\nnext-line\n")
	var out bytes.Buffer
	calls := 0
	err := confirmUninstall(reader, &out, func(req privilegedRequest) (privilegedResult, error) {
		calls++
		if reader.Len() != len("next-line\n") {
			t.Fatal("Uninstall consumed input before elevation")
		}
		return privilegedResult{Status: "uninstalled", IdentityPreserved: "verified"}, nil
	})
	if err != nil || calls != 1 {
		t.Fatalf("Confirmation failed: %v, calls=%d", err, calls)
	}
	if _, err := readConfirmationLine(strings.NewReader(strings.Repeat("x", 129) + "\n")); err == nil {
		t.Fatal("Unbounded confirmation accepted")
	}
}

func TestInstallationOutcomeUsesIdentityAndPowerChoices(t *testing.T) {
	s := &liveSelection{firewalldActive: true}
	for _, identity := range []string{"verified", "not_verified"} {
		for _, power := range []string{"preserve", "enable", "disable"} {
			t.Run(identity+"_"+power, func(t *testing.T) {
				var out bytes.Buffer
				showInstallationOutcome(&out, s,
					privilegedRequest{Action: "install", Power: power},
					privilegedResult{Status: "installed_cleanup_required", IdentityPreserved: identity})
				text := out.String()
				for _, phrase := range []string{"refresh", "Scan nearby", "Avahi discovery is not confirmed",
					"firewalld is active", "Persistent WOL configuration was left unchanged", "-recover",
					"https://bestow-regional.api.smartthings.com/invite/1J2Qy7ZkxL20",
					"Never forward the agent port to the Internet",
					"pre-install observations, not proof of discovery or connectivity"} {
					if !strings.Contains(text, phrase) {
						t.Fatalf("missing %q: %s", phrase, text)
					}
				}
				if identity == "verified" {
					if !strings.Contains(text, "Existing agent identity verified.") ||
						!strings.Contains(text, "Only if no device is registered") ||
						strings.Contains(text, "For first-time onboarding") {
						t.Fatal(text)
					}
				} else if !strings.Contains(text, "For first-time onboarding") ||
					strings.Contains(text, "Existing agent identity verified.") {
					t.Fatal(text)
				}
				if power != "disable" {
					for _, phrase := range []string{"sudo cat /var/lib/linux-host-agent/control-token",
						"run0 cat /var/lib/linux-host-agent/control-token",
						"su -c 'cat /var/lib/linux-host-agent/control-token' (requires the root password)",
						"do not record, screenshot, log or share",
						"Enable shutdown/reboot/suspend (allowPowerCommands)",
						"Power control key (64 hex chars) [controlKey]"} {
						if !strings.Contains(text, phrase) {
							t.Fatalf("missing private key guidance %q: %s", phrase, text)
						}
					}
				}
				switch power {
				case "enable":
					if !strings.Contains(text, "allowPowerCommands") || !strings.Contains(text, "controlKey") ||
						!strings.Contains(text, "does not verify key equality") {
						t.Fatal(text)
					}
				case "preserve":
					if !strings.Contains(text, "unchanged and already configured control key normally needs no update") {
						t.Fatal(text)
					}
				case "disable":
					if !strings.Contains(text, "no control key setup is needed") || strings.Contains(text, "allowPower") ||
						strings.Contains(text, "/var/lib/linux-host-agent/control-token") ||
						strings.Contains(text, "Power control key (64 hex chars)") ||
						strings.Contains(text, "Enable shutdown/reboot/suspend") {
						t.Fatal(text)
					}
				}
			})
		}
	}
}

func TestNetworkObservationNeverInfersConnectivityFromMissingFirewallEvidence(t *testing.T) {
	info := apiInspect{}
	got := observeNetwork(info, false)
	if got.AvahiPrerequisites != "not_verified" || got.Firewalld != "not_verified" {
		t.Fatalf("missing probes claimed verification: %+v", got)
	}
	info.Checks = []apiCheck{{ID: "avahi_discovery", Status: "passed"}}
	got = observeNetwork(info, true)
	if got.AvahiPrerequisites != "passed" || got.Firewalld != "active" {
		t.Fatalf("confirmed observations lost: %+v", got)
	}
}

func TestInstallationOutcomeDistinguishesNewInstallAndUnverifiedUpgrade(t *testing.T) {
	for _, tc := range []struct {
		action   string
		identity string
		want     string
		absent   string
	}{
		{"install", "not_verified", "New agent installation completed;", "Previous agent identity was not verified."},
		{"upgrade", "not_verified", "Previous agent identity was not verified.", "New agent installation completed;"},
		{"install", "verified", "Existing agent identity verified.", "New agent installation completed;"},
	} {
		var out bytes.Buffer
		showInstallationOutcome(&out, &liveSelection{},
			privilegedRequest{Action: tc.action, Power: "preserve"},
			privilegedResult{Status: "installed", IdentityPreserved: tc.identity})
		if !strings.Contains(out.String(), tc.want) || strings.Contains(out.String(), tc.absent) {
			t.Fatalf("unexpected wording: %s", out.String())
		}
	}
}

func TestPersistentWOLWizardReviewAndConsent(t *testing.T) {
	client := fixtureClient(t)
	info, err := client.inspect()
	if err != nil {
		t.Fatal(err)
	}
	s := newLiveSelection(client, info, nil)
	if s.wolChoice != "keep" {
		t.Fatal("Upgrade must default to Keep")
	}
	s.wolChoice, s.wolNIC = "configure", "LAN0"
	preview := s.installPreview()
	for _, want := range []string{"LAN0", "02:11:22:33:44:55", "NetworkManager connection", "Wired connection 1", "Hardware support is checked after authorization"} {
		if !strings.Contains(preview, want) {
			t.Fatalf("Preview missing %q: %s", want, preview)
		}
	}
	req, err := approvedRootRequest(s)
	if err != nil || req.WOLPlanDigest != strings.Repeat("a", 64) || req.WOLInterface == nil || *req.WOLInterface != "LAN0" {
		t.Fatalf("WOL consent was lost: %+v (%v)", req, err)
	}
	s.wolChoice = "leave"
	req, err = approvedRootRequest(s)
	if err != nil || req.WOLPlanDigest != "" || req.WOLInterface != nil {
		t.Fatalf("Leave must preserve policy: %+v (%v)", req, err)
	}
}

func TestWOLManagementRequiresSeparateRemovalConsent(t *testing.T) {
	for _, tc := range []struct {
		input string
		want  int
	}{
		{"LAN0\nn\n", 1},
		{"LAN0\ny\nno\n", 1},
		{"LAN0\ny\nREMOVE\n", 2},
	} {
		var out bytes.Buffer
		calls := 0
		err := manageWOL(strings.NewReader(tc.input), &out, false, func(req privilegedRequest) (privilegedResult, error) {
			calls++
			if req.WOLInterface == nil || *req.WOLInterface != "LAN0" || req.validate() != nil {
				t.Fatalf("Invalid WOL request: %+v", req)
			}
			if calls == 1 && req.Action == "wol-check" {
				return privilegedResult{Status: "passed", WOLStatus: "managed"}, nil
			}
			if calls == 2 && req.Action == "wol-remove" {
				return privilegedResult{Status: "passed", WOLStatus: "removed"}, nil
			}
			t.Fatalf("Unexpected WOL request: %+v", req)
			return privilegedResult{}, nil
		})
		if err != nil || calls != tc.want {
			t.Fatalf("Consent mismatch: %d / %d (%v)", calls, tc.want, err)
		}
	}
}

func TestFreshWOLDefaultAndUnsupportedCompletion(t *testing.T) {
	pc := &installerHardware{Board: "absent", WakeOnLAN: "unknown", Suspend: "unknown"}
	if defaultWOLChoice(false, "LAN0", pc) != "configure" || defaultWOLChoice(true, "LAN0", pc) != "keep" ||
		defaultWOLChoice(false, "", pc) != "keep" {
		t.Fatal("Incorrect fresh/upgrade WOL default")
	}
	reply, err := validatedPrivilegedReply([]byte(`{"schema_version":1,"operation":"install","status":"installed","wol_status":"unsupported","secrets_included":false}`), "install")
	if err != nil || reply.WOLStatus != "unsupported" {
		t.Fatalf("Unsupported warning lost: %+v (%v)", reply, err)
	}
	var out bytes.Buffer
	showInstallationOutcome(&out, &liveSelection{}, privilegedRequest{Action: "install", WOLPlanDigest: strings.Repeat("a", 64)}, reply)
	if !strings.Contains(out.String(), "Wake-on-LAN is not supported by this adapter") ||
		strings.Contains(out.String(), "Persistent WOL configuration was verified") {
		t.Fatal(out.String())
	}
	if _, err := validatedPrivilegedReply([]byte(`{"schema_version":1,"operation":"status","status":"passed","wol_status":"unsupported","secrets_included":false}`), "status"); err == nil {
		t.Fatal("Unsupported warning accepted for an unrelated operation")
	}
}

func TestUnknownWOLCompletion(t *testing.T) {
	reply, err := validatedPrivilegedReply([]byte(`{"schema_version":1,"operation":"install","status":"installed","wol_status":"capability_unknown","secrets_included":false}`), "install")
	if err != nil || reply.WOLStatus != "capability_unknown" {
		t.Fatalf("Unknown WOL warning lost: %+v (%v)", reply, err)
	}
	var out bytes.Buffer
	showInstallationOutcome(&out, &liveSelection{}, privilegedRequest{Action: "install", WOLPlanDigest: strings.Repeat("a", 64)}, reply)
	if !strings.Contains(out.String(), "Wake-on-LAN could not be checked") ||
		strings.Contains(out.String(), "Persistent WOL configuration was verified") {
		t.Fatal(out.String())
	}
	if _, err := validatedPrivilegedReply([]byte(`{"schema_version":1,"operation":"status","status":"passed","wol_status":"capability_unknown","secrets_included":false}`), "status"); err == nil {
		t.Fatal("Unrelated operation accepted unknown WOL warning")
	}
}

func TestRetainedStateRequiresExplicitReuseConsent(t *testing.T) {
	inspect := strings.Replace(pcInspectionFixture(), `"detected":true`, `"detected":false,"retained_state_present":true`, 1)
	inspect = strings.Replace(inspect, `"service_file":"present"`, `"service_file":"absent"`, 1)
	inspect = strings.Replace(inspect, `"power_dropin":"present"`, `"power_dropin":"absent"`, 1)
	inspect = strings.Replace(inspect, `"agent_service_state":"active"`, `"agent_service_state":"unknown"`, 1)
	inspect = strings.Replace(inspect, `"agent_service_enabled":"enabled"`, `"agent_service_enabled":"unknown"`, 1)
	plan := strings.Replace(fixturePlan, `"secrets_included":false`, `"retained_state_candidate":true,"secrets_included":false`, 1)
	client := scriptClient(t, `#!/bin/sh
case "$1" in
inspect) printf '%s\n' '`+inspect+`' ;;
plan) printf '`+plan+`\n' preserve false ;;
*) exit 2 ;;
esac
`)
	info, err := client.inspect()
	if err != nil {
		t.Fatal(err)
	}
	s := newLiveSelectionWithNIC(client, info, nil, func(string) string { return "LAN0" })
	if s.wolChoice != "keep" || s.installConfirmation() != "REUSE" || !strings.Contains(s.installPreview(), "Retained installation data found") {
		t.Fatal("Retained state was not disclosed or WOL was not preserved")
	}
	for _, tc := range []struct {
		input string
		want  bool
	}{
		{"s\nk\nk\nINSTALL\nquit\n", false},
		{"s\nk\nk\nREUSE\n", true},
		{"s\nk\nk\nREUSE", false},
	} {
		var output bytes.Buffer
		called := false
		err := runLiveAccessibleWithHubsMode(strings.NewReader(tc.input), &output, client, info, nil, true, func(s *liveSelection) error {
			called = true
			req, err := approvedRootRequest(s)
			if err != nil || req.Action != "install" || !req.ReuseRetained {
				t.Fatalf("Consent missing: %+v (%v)", req, err)
			}
			return nil
		})
		if err != nil || called != tc.want {
			t.Fatalf("Wrong reuse confirmation result: %v, %v, %s", called, err, output.String())
		}
	}
	for _, word := range []string{"INSTALL", "REUSE"} {
		o, err := parseCLI([]string{"install", "--confirm", word})
		if err != nil {
			t.Fatal(err)
		}
		req, err := cliInstallRequest(o, client, info)
		if word == "REUSE" {
			if err != nil || !req.ReuseRetained {
				t.Fatalf("CLI REUSE missing: %+v (%v)", req, err)
			}
		} else if err == nil {
			t.Fatal("CLI INSTALL adopted orphan state")
		}
	}
}

func TestInstallationOutcomeHardwareShutdownWarning(t *testing.T) {
	for _, tc := range hardwareWarningCases() {
		t.Run(tc.board+"_"+tc.power+"_"+tc.dropin, func(t *testing.T) {
			s := &liveSelection{}
			s.inspection.Hardware = hardwareFixture(tc.board)
			s.inspection.Installation.PowerDropin = tc.dropin
			power := map[string]string{"enabled": "enable", "keep": "preserve", "disabled": "disable"}[tc.power]
			var out bytes.Buffer
			showInstallationOutcome(&out, s, privilegedRequest{Action: "upgrade", Power: power},
				privilegedResult{Status: "installed", IdentityPreserved: "verified"})
			body := out.String()
			if tc.warning == "" {
				if strings.Contains(body, "WARNING: Shutdown is one-way:") ||
					strings.Contains(body, "WARNING: Wake and suspend are not confirmed.") {
					t.Fatal("unexpected shutdown warning: " + body)
				}
			} else if !strings.Contains(body, "WARNING: "+tc.warning) || !strings.Contains(body, "local") {
				t.Fatal("missing completion warning: " + body)
			}
		})
	}
}

func TestAccessibleUpgradeDoesNotRequestHub(t *testing.T) {
	client := fixtureClient(t)
	info, err := client.inspect()
	if err != nil {
		t.Fatal(err)
	}
	for _, hubs := range [][]discoveredHub{nil, {{IPv4: "192.168.1.10", Port: 80}}} {
		var output bytes.Buffer
		called := false
		err := runLiveAccessibleWithHubsMode(strings.NewReader("back\nk\nk\nINSTALL\n"), &output, client, info, hubs, true, func(s *liveSelection) error {
			called = true
			req, err := approvedRootRequest(s)
			if err != nil || req.Action != "upgrade" || req.Power != "preserve" || req.WOLInterface != nil || req.WOLPlanDigest != "" {
				t.Fatalf("unexpected upgrade request: %+v, %v", req, err)
			}
			return nil
		})
		if err != nil || !called || strings.Contains(output.String(), "Which SmartThings hub") || strings.Contains(output.String(), "Enter your SmartThings hub IP") || !strings.Contains(output.String(), "Keep existing setup") {
			t.Fatalf("unexpected upgrade flow: %v, %t, %s", err, called, output.String())
		}
	}
}
