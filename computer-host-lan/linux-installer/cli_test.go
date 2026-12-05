package main

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

func TestCLIHelpDescribesUnsignedReleaseAndConsentBoundary(t *testing.T) {
	var out strings.Builder
	if code := runCLI([]string{"--help"}, &out); code != 0 {
		t.Fatalf("help failed: %d", code)
	}
	got := out.String()
	for _, want := range []string{
		"Computer Host LAN — noninteractive installer",
		"Plan is unprivileged and never requests authorization.",
		"preauthorized administrator access",
		"unsigned; verify the published SHA-256 checksum",
		"integrity, not publisher identity",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("help missing %q", want)
		}
	}
	for _, obsolete := range []string{"development only", "eventual release"} {
		if strings.Contains(got, obsolete) {
			t.Errorf("help contains obsolete wording %q", obsolete)
		}
	}
}

func TestCLIRejectsAmbiguousOrUnauthorizedOptions(t *testing.T) {
	cases := [][]string{
		nil, {"install"}, {"install", "--confirm", "install"},
		{"install", "--confirm", "UPGRADE"}, {"upgrade", "--confirm", "INSTALL"},
		{"install", "--confirm", "INSTALL", "--confirm", "INSTALL"},
		{"install", "--confirm", "INSTALL", "--power", "enable", "--power", "disable"},
		{"install", "--confirm", "INSTALL", "--power"},
		{"install", "--confirm", "INSTALL", "--power", "enabled"},
		{"install", "--confirm", "INSTALL", "--wol-interface", ".."},
		{"install", "--confirm", "INSTALL", "--wol-interface", ""},
		{"install", "--confirm", "INSTALL", "--elevation", "su"},
		{"install", "--confirm", "INSTALL", "--configure-wol", "yes"},
		{"install", "--confirm", "INSTALL", "--adopt-retained-state", "yes"},
		{"install", "--confirm", "INSTALL", "--python", "/usr/bin/python3"},
		{"install", "--confirm", "INSTALL", "--source", "/tmp/source"},
		{"install", "--confirm", "INSTALL", "-root-bootstrap"},
		{"uninstall", "--confirm", "UNINSTALL", "--power", "preserve"},
		{"recover", "--confirm", "RECOVER", "--wol-interface", "eth0"},
		{"status", "--confirm", ""}, {"status", "--elevation", "auto", "extra"},
		{"rollback", "--confirm", "ROLLBACK"}, {"status", "--request", "{}"},
		{"restore", "--snapshot", "snapshot-abcdefgh", "--confirm", "RESTORE"},
		{"adopt", "--confirm", "ADOPT"},
		{"plan"}, {"plan", "--action", "uninstall"},
		{"plan", "--action", "install", "--confirm", "INSTALL"},
		{"plan", "--action", "upgrade", "--elevation", "auto"},
		{"plan", "--action", "repair", "--action", "upgrade"},
		{"upgrade", "--confirm", "UPGRADE", "--action", "install"},
	}
	for _, args := range cases {
		t.Run(strings.Join(args, "_"), func(t *testing.T) {
			result, code := executeCLI(args, false,
				func(cliOptions) (cliPrepared, error) {
					t.Fatal("invalid arguments reached preflight")
					return cliPrepared{}, nil
				}, func(privilegedRequest, bool, string) (privilegedResult, error) {
					t.Fatal("invalid arguments reached authorization")
					return privilegedResult{}, nil
				})
			if code != 2 || result.ErrorCode != "invalid_cli_arguments" || result.SecretsIncluded {
				t.Fatalf("unexpected rejection: %+v, %d", result, code)
			}
		})
	}
}

func TestCLIRejectsRootBeforePreflight(t *testing.T) {
	for _, args := range [][]string{{"status"}, {"install", "--confirm", "INSTALL"}} {
		result, code := executeCLI(args, true, nil, nil)
		if code != 2 || result.ErrorCode != "run_as_normal_user" {
			t.Fatalf("root invocation not rejected: %+v, %d", result, code)
		}
	}
}

func TestCLIInstallPreflightReusesWizardAndRequiresMatchingAction(t *testing.T) {
	api := fixtureClient(t)
	info, err := api.inspect()
	if err != nil {
		t.Fatal(err)
	}
	for _, action := range []string{"install", "upgrade", "repair"} {
		opts, err := parseCLI([]string{action, "--confirm", strings.ToUpper(action),
			"--power", "disable", "--wol-interface", "LAN0", "--elevation", "sudo"})
		if err != nil {
			t.Fatal(err)
		}
		detected := info
		detected.Installation.Detected = action != "install"
		req, err := cliInstallRequest(opts, api, detected)
		if err != nil || req.Action != action || req.Power != "disable" ||
			req.WOLInterface == nil || *req.WOLInterface != "LAN0" || req.SchemaVersion != 1 {
			t.Fatalf("unexpected request: %+v, %v", req, err)
		}
		detected.Installation.Detected = !detected.Installation.Detected
		if _, err := cliInstallRequest(opts, api, detected); err == nil {
			t.Fatal("operation mismatch accepted")
		}
	}
	opts, err := parseCLI([]string{"upgrade", "--confirm", "UPGRADE"})
	if err != nil {
		t.Fatal(err)
	}
	info.Python.VersionSupported = false
	if _, err := cliInstallRequest(opts, api, info); err == nil {
		t.Fatal("unsupported interpreter accepted")
	}
}

func TestCLINoninstallRequestsRetainProtectedSchema(t *testing.T) {
	for _, action := range []string{"status", "uninstall", "recover"} {
		args := []string{action}
		if action != "status" {
			args = append(args, "--confirm", strings.ToUpper(action))
		}
		result, code := executeCLI(args, false, prepareCLIRequest,
			func(req privilegedRequest, interactive bool, method string) (privilegedResult, error) {
				version := 1
				reply := privilegedResult{SchemaVersion: 1, Operation: action, Status: "passed"}
				if action == "uninstall" {
					version = 2
					reply.Status = "uninstalled"
					reply.IdentityPreserved = "verified"
				} else if action == "recover" {
					reply.RecoveryStatus = "nothing_to_recover"
				} else {
					reply.PrivilegedTransactionState = "none"
				}
				if req.Action != action || req.SchemaVersion != version || req.Power != "" ||
					req.WOLInterface != nil || interactive || method != "auto" {
					t.Fatalf("wrong authorization request: %+v, %v, %s", req, interactive, method)
				}
				return reply, nil
			})
		if code != 0 || result.Operation != action {
			t.Fatalf("unexpected outcome: %+v, %d", result, code)
		}
	}
}

func TestCLIResultAndExitCodeContracts(t *testing.T) {
	for _, tc := range []struct {
		name   string
		reply  privilegedResult
		err    error
		code   int
		status string
		error  string
	}{
		{"success", privilegedResult{SchemaVersion: 1, Operation: "upgrade", Status: "installed", IdentityPreserved: "verified"}, nil, 0, "installed", ""},
		{"cleanup", privilegedResult{SchemaVersion: 1, Operation: "upgrade", Status: "installed_cleanup_required"}, nil, 3, "installed_cleanup_required", ""},
		{"recovery", privilegedResult{SchemaVersion: 1, Operation: "upgrade", Status: "error", ErrorCode: "recovery_required"}, errors.New("fixture"), 3, "error", "recovery_required"},
		{"missing recovery helper", privilegedResult{SchemaVersion: 1, Operation: "upgrade", Status: "error", ErrorCode: "recovery_helper_missing"}, errors.New("fixture"), 3, "error", "recovery_helper_missing"},
		{"rollback", privilegedResult{SchemaVersion: 1, Operation: "upgrade", Status: "error", ErrorCode: "rolled_back"}, errors.New("fixture"), 1, "error", "rolled_back"},
		{"authorization unavailable", privilegedResult{}, &authorizationUnavailableError{cause: errors.New("private path")}, 1, "error", "authorization_unavailable"},
		{"lost reply", privilegedResult{}, errors.New("private output"), 1, "error", "outcome_unknown"},
		{"wrong action", privilegedResult{SchemaVersion: 1, Operation: "install", Status: "installed"}, nil, 1, "error", "outcome_unknown"},
		{"secret flag", privilegedResult{SchemaVersion: 1, Operation: "upgrade", Status: "installed", SecretsIncluded: true}, nil, 1, "error", "outcome_unknown"},
		{"unknown code", privilegedResult{SchemaVersion: 1, Operation: "upgrade", Status: "error", ErrorCode: "private output"}, errors.New("private output"), 1, "error", "outcome_unknown"},
		{"conflicting success", privilegedResult{SchemaVersion: 1, Operation: "upgrade", Status: "installed"}, errors.New("fixture"), 1, "error", "outcome_unknown"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			result, code := executeCLI([]string{"upgrade", "--confirm", "UPGRADE", "--elevation", "doas"}, false,
				func(o cliOptions) (cliPrepared, error) {
					return cliPrepared{request: privilegedRequest{SchemaVersion: 1, Action: o.action, Power: o.power}}, nil
				}, func(req privilegedRequest, interactive bool, method string) (privilegedResult, error) {
					if interactive || method != "doas" || req.Power != "preserve" {
						t.Fatal("incorrect authorization options")
					}
					return tc.reply, tc.err
				})
			if code != tc.code || result.Status != tc.status || result.ErrorCode != tc.error || result.SecretsIncluded {
				t.Fatalf("unexpected result: %+v, %d", result, code)
			}
		})
	}
}

func TestCLIPreflightFailureDoesNotAuthorize(t *testing.T) {
	result, code := executeCLI([]string{"install", "--confirm", "INSTALL"}, false,
		func(cliOptions) (cliPrepared, error) {
			return cliPrepared{}, errors.New("private path")
		}, nil)
	if code != 1 || result.ErrorCode != "preflight_failed" || result.SecretsIncluded {
		t.Fatalf("unexpected result: %+v, %d", result, code)
	}
}

func TestCLIStatusExitCodes(t *testing.T) {
	for _, tc := range []struct {
		state string
		code  int
	}{
		{"none", 0},
		{"in_progress", 3},
		{"incomplete", 3},
		{"recovery_required", 3},
		{"", 1},
	} {
		t.Run(tc.state, func(t *testing.T) {
			result, code := executeCLI([]string{"status"}, false, prepareCLIRequest,
				func(req privilegedRequest, interactive bool, method string) (privilegedResult, error) {
					return privilegedResult{
						SchemaVersion: 1, Operation: req.Action, Status: "passed",
						PrivilegedTransactionState: tc.state,
					}, nil
				})
			if code != tc.code || result.SecretsIncluded {
				t.Fatalf("unexpected status outcome: %+v, %d", result, code)
			}
			if tc.state == "" {
				if result.ErrorCode != "outcome_unknown" {
					t.Fatalf("empty state accepted: %+v", result)
				}
			} else if result.Status != "passed" || result.PrivilegedTransactionState != tc.state {
				t.Fatalf("status evidence lost: %+v", result)
			}
		})
	}
}

func TestCLINothingToRecover(t *testing.T) {
	result, code := executeCLI([]string{"recover", "--confirm", "RECOVER"}, false, prepareCLIRequest,
		func(req privilegedRequest, interactive bool, method string) (privilegedResult, error) {
			return privilegedResult{SchemaVersion: 1, Operation: req.Action, Status: "passed", RecoveryStatus: "nothing_to_recover"}, nil
		})
	if code != 0 || result.RecoveryStatus != "nothing_to_recover" || result.CredentialContinuity != "not_verified" || result.ContinuityReason != "" {
		t.Fatalf("unexpected clean recovery outcome: %+v, %d", result, code)
	}
}

func TestCLIPlanUsesSharedPreflightWithoutAuthorization(t *testing.T) {
	api := fixtureClient(t)
	info, err := api.inspect()
	if err != nil {
		t.Fatal(err)
	}
	for _, action := range []string{"install", "upgrade", "repair"} {
		info.Installation.Detected = action != "install"
		result, code := executeCLI([]string{"plan", "--action", action, "--power", "enable",
			"--wol-interface", "LAN0"}, false,
			func(o cliOptions) (cliPrepared, error) {
				return cliInstallPreflight(o, api, info, true)
			}, func(privilegedRequest, bool, string) (privilegedResult, error) {
				t.Fatal("read-only plan reached authorization")
				return privilegedResult{}, nil
			})
		if code != 0 || result.Status != "planned" || result.Operation != "plan" ||
			result.PlannedAction != action || result.Plan == nil || result.Plan.ChangesApplied ||
			result.Plan.RuntimeVerified || result.Plan.SecretsIncluded || result.SecretsIncluded ||
			result.PrivilegedTransactionState != "unknown" || result.IdentityPreserved != "not_verified" ||
			result.Plan.PowerOption != "enable" || !result.Plan.WOLInterfaceRequested ||
			result.Network == nil || result.Network.Firewalld != "active" || result.Onboarding != "" {
			t.Fatalf("unexpected plan: %+v, %d", result, code)
		}
	}
	info.Installation.Detected = true
	result, code := executeCLI([]string{"plan", "--action", "install"}, false,
		func(o cliOptions) (cliPrepared, error) {
			return cliInstallPreflight(o, api, info, false)
		}, nil)
	if code != 1 || result.ErrorCode != "preflight_failed" || result.Plan != nil {
		t.Fatalf("mismatched plan accepted: %+v, %d", result, code)
	}
}

func TestCLIInstallOutcomeCarriesScopedNetworkAndOnboarding(t *testing.T) {
	for _, identity := range []string{"verified", "not_verified"} {
		api := fixtureClient(t)
		info, err := api.inspect()
		if err != nil {
			t.Fatal(err)
		}
		result, code := executeCLI([]string{"upgrade", "--confirm", "UPGRADE"}, false,
			func(o cliOptions) (cliPrepared, error) {
				return cliInstallPreflight(o, api, info, false)
			}, func(req privilegedRequest, interactive bool, method string) (privilegedResult, error) {
				return privilegedResult{SchemaVersion: 1, Operation: req.Action,
					Status: "installed", IdentityPreserved: identity}, nil
			})
		want := "check_or_discover"
		if identity == "verified" {
			want = "check_existing_device"
		}
		if code != 0 || result.Onboarding != want || result.Network == nil ||
			result.Network.Firewalld != "not_verified" || result.Plan != nil {
			t.Fatalf("unexpected completion: %+v, %d", result, code)
		}
	}
}

func TestCLIReportsBlockedChecksEvenWhenPlanFails(t *testing.T) {
	api := fixtureClient(t)
	info, err := api.inspect()
	if err != nil {
		t.Fatal(err)
	}
	info.Checks = append(info.Checks,
		apiCheck{ID: "systemd_pid1", Status: "blocked"},
		apiCheck{ID: "tool_systemctl", Status: "blocked"})
	for _, args := range [][]string{
		{"plan", "--action", "upgrade"},
		{"upgrade", "--confirm", "UPGRADE"},
	} {
		for _, planAPI := range []apiClient{api, scriptClient(t, "#!/bin/sh\nexit 1\n")} {
			result, code := executeCLI(args, false,
				func(o cliOptions) (cliPrepared, error) {
					return cliInstallPreflight(o, planAPI, info, false)
				}, func(privilegedRequest, bool, string) (privilegedResult, error) {
					t.Fatal("blocked preflight reached authorization")
					return privilegedResult{}, nil
				})
			if code != 1 || result.ErrorCode != "preflight_failed" ||
				result.Plan != nil || result.SecretsIncluded {
				t.Fatalf("unexpected failure: %+v, %d", result, code)
			}
			if args[0] == "plan" && result.PlannedAction != "upgrade" {
				t.Fatal("requested action missing")
			}
			raw, err := json.Marshal(result)
			if err != nil {
				t.Fatal(err)
			}
			var decoded struct {
				Checks []apiCheck `json:"checks"`
			}
			if err := json.Unmarshal(raw, &decoded); err != nil {
				t.Fatal(err)
			}
			if len(decoded.Checks) != len(info.Checks) {
				t.Fatalf("missing check evidence: %s", raw)
			}
			for i, check := range info.Checks {
				if decoded.Checks[i] != check {
					t.Fatalf("check evidence changed: %s", raw)
				}
			}
		}
	}
}

func TestCLIInspectionDiagnosticsRefuseUnknownValues(t *testing.T) {
	for _, checks := range [][]apiCheck{
		nil,
		{{ID: "private-path", Status: "blocked"}},
		{{ID: "systemd_pid1", Status: "private-data"}},
		{{ID: "systemd_pid1", Status: "passed"}, {ID: "systemd_pid1", Status: "blocked"}},
	} {
		result, code := executeCLI([]string{"plan", "--action", "install"}, false,
			func(o cliOptions) (cliPrepared, error) {
				return cliInstallPreflight(o, apiClient{}, apiInspect{Checks: checks}, false)
			}, nil)
		if code != 1 || result.ErrorCode != "preflight_failed" || len(result.Checks) != 0 {
			t.Fatalf("unsafe diagnostics: %+v, %d", result, code)
		}
	}
}

func TestCLIInspectorRejectsDuplicateCheckIDs(t *testing.T) {
	duplicate := strings.Replace(fixtureInspect, `"id":"avahi_discovery"`, `"id":"linux"`, 1)
	api := scriptClient(t, "#!/bin/sh\ncat <<'JSON'\n"+duplicate+"\nJSON\n")
	if _, err := api.inspect(); err == nil {
		t.Fatal("duplicate inspector check accepted")
	}
}

func TestPersistentWOLCLIRequiresReviewedDigest(t *testing.T) {
	api := fixtureClient(t)
	info, err := api.inspect()
	if err != nil {
		t.Fatal(err)
	}
	o, err := parseCLI([]string{"plan", "--action", "upgrade", "--wol", "configure", "--wol-interface", "LAN0"})
	if err != nil {
		t.Fatal(err)
	}
	p, err := cliInstallPreflight(o, api, info, false)
	if err != nil || p.plan == nil || p.plan.WOLPolicy == nil {
		t.Fatalf("Missing reviewed WOL plan: %+v (%v)", p, err)
	}
	for _, digest := range []string{strings.Repeat("a", 64), strings.Repeat("b", 64)} {
		o, err := parseCLI([]string{"upgrade", "--confirm", "UPGRADE", "--wol", "configure", "--wol-interface", "LAN0", "--wol-plan-digest", digest})
		if err != nil {
			t.Fatal(err)
		}
		prepared, err := cliInstallPreflight(o, api, info, false)
		if digest == strings.Repeat("a", 64) {
			if err != nil || prepared.request.WOLPlanDigest != digest {
				t.Fatalf("Approved digest lost: %+v (%v)", prepared, err)
			}
		} else if err == nil {
			t.Fatal("Stale approval accepted")
		}
	}
	for _, args := range [][]string{
		{"upgrade", "--confirm", "UPGRADE", "--wol", "configure", "--wol-interface", "LAN0"},
		{"upgrade", "--confirm", "UPGRADE", "--wol", "configure", "--wol-interface", "lo", "--wol-plan-digest", strings.Repeat("a", 64)},
		{"upgrade", "--confirm", "UPGRADE", "--wol", "keep", "--wol-interface", "LAN0"},
		{"wol-remove", "--wol-interface", "LAN0"},
	} {
		if _, err := parseCLI(args); err == nil {
			t.Fatalf("Unsafe invocation accepted: %v", args)
		}
	}
}

func TestCLIUnsafeParentBlockedRecoveryRetainsExitThree(t *testing.T) {
	result, code := executeCLI([]string{"recover", "--confirm", "RECOVER"}, false,
		func(o cliOptions) (cliPrepared, error) {
			return cliPrepared{request: privilegedRequest{SchemaVersion: 1, Action: o.action}}, nil
		},
		func(req privilegedRequest, interactive bool, method string) (privilegedResult, error) {
			return privilegedResult{
				SchemaVersion: 1, Status: "error", Operation: req.Action,
				ErrorCode: "unsafe_managed_parent", PrivilegedTransactionState: "recovery_required",
			}, errors.New("blocked recovery")
		})
	if code != 3 || result.ErrorCode != "unsafe_managed_parent" || result.PrivilegedTransactionState != "recovery_required" {
		t.Fatalf("blocked recovery lost its diagnosis or pending state: %+v %d", result, code)
	}
}

func TestCLIHardwarePolicyAndWarnings(t *testing.T) {
	for _, board := range []string{"absent", "non_pi", "pi", "unknown", ""} {
		t.Run(board, func(t *testing.T) {
			api := fixtureClient(t)
			info, err := api.inspect()
			if err != nil {
				t.Fatal(err)
			}
			info.Hardware = hardwareFixture(board)
			if info.Hardware != nil {
				info.Hardware.Model = "private-fixture-model"
			}
			allowed := board == "absent" || board == "non_pi"
			for _, action := range []string{"install", "upgrade", "repair"} {
				info.Installation.Detected = action != "install"
				info.Installation.PowerDropin = "absent"
				if info.Installation.Detected {
					info.Installation.PowerDropin = "present"
				}
				for _, power := range []string{"enable", "preserve", "disable"} {
					for _, wol := range []string{"keep", "leave", "pin", "configure"} {
						for _, preview := range []bool{false, true} {
							args := []string{action, "--confirm", strings.ToUpper(action)}
							if preview {
								args = []string{"plan", "--action", action}
							}
							args = append(args, "--power", power)
							if wol == "pin" || wol == "configure" {
								args = append(args, "--wol-interface", "LAN0")
								if wol == "configure" {
									args = append(args, "--wol", "configure")
									if !preview {
										args = append(args, "--wol-plan-digest", strings.Repeat("a", 64))
									}
								}
							} else {
								args = append(args, "--wol", wol)
							}
							refused := !allowed && (wol == "pin" || wol == "configure")
							calls := 0
							result, code := executeCLI(args, false, func(o cliOptions) (cliPrepared, error) {
								return cliInstallPreflight(o, api, info, false)
							}, func(req privilegedRequest, interactive bool, method string) (privilegedResult, error) {
								calls++
								if refused || preview || interactive || req.Power != power ||
									(req.WOLInterface != nil) != (wol == "pin" || wol == "configure") ||
									(req.WOLPlanDigest != "") != (wol == "configure") {
									t.Fatalf("unexpected authorization: %+v", req)
								}
								return privilegedResult{SchemaVersion: 1, Operation: action, Status: "installed", IdentityPreserved: "verified"}, nil
							})
							h := result.Hardware
							wantBoard := board
							if board == "" {
								wantBoard = "unknown"
							}
							if h == nil || h.Board != wantBoard || h.ObservationReported != (board != "") ||
								h.NewWOLPolicyEligible != allowed || result.SecretsIncluded {
								t.Fatalf("wrong hardware evidence: %+v", result)
							}
							wantWarning := ""
							if !allowed && (power == "enable" || (power == "preserve" && info.Installation.Detected)) {
								wantWarning = "Wake and suspend are not confirmed."
								if board == "pi" {
									wantWarning = "Shutdown is one-way:"
								}
							}
							if (wantWarning == "" && h.ShutdownWarning != "") ||
								(wantWarning != "" && !strings.HasPrefix(h.ShutdownWarning, wantWarning)) {
								t.Fatalf("wrong warning: %+v", h)
							}
							raw, err := json.Marshal(result)
							if err != nil || strings.Contains(string(raw), "private-fixture-model") {
								t.Fatalf("unsafe hardware result: %s (%v)", raw, err)
							}
							if refused {
								if code != 1 || result.ErrorCode != "preflight_failed" || result.PreflightReason != "wol_hardware_unavailable" || calls != 0 || result.Plan != nil {
									t.Fatalf("hardware request not refused: %+v code=%d calls=%d", result, code, calls)
								}
							} else if code != 0 || result.PreflightReason != "" ||
								(preview && (calls != 0 || result.Plan == nil)) || (!preview && calls != 1) {
								t.Fatalf("valid path failed: %+v code=%d calls=%d", result, code, calls)
							}
						}
					}
				}
			}
		})
	}
}

func TestCLIHardwareRefusalFromFreshPlanIsNotSwallowed(t *testing.T) {
	api := scriptClient(t, `#!/bin/sh
printf '%s\n' '{"schema_version":1,"operation":"plan","mode":"read_only","error":{"code":"wol_hardware_unavailable"}}' >&2
exit 2
`)
	info, err := fixtureClient(t).inspect()
	if err != nil {
		t.Fatal(err)
	}
	result, code := executeCLI([]string{"plan", "--action", "upgrade", "--wol-interface", "LAN0"}, false,
		func(o cliOptions) (cliPrepared, error) { return cliInstallPreflight(o, api, info, false) },
		func(privilegedRequest, bool, string) (privilegedResult, error) {
			t.Fatal("refusal reached authorization")
			return privilegedResult{}, nil
		})
	if code != 1 || result.ErrorCode != "preflight_failed" || result.PreflightReason != "wol_hardware_unavailable" || result.Plan != nil {
		t.Fatalf("fresh refusal was lost: %+v (%d)", result, code)
	}
}

func TestCLIHistoricalWOLRoutesDoNotRequireBoardObservation(t *testing.T) {
	for _, action := range []string{"wol-check", "wol-remove"} {
		args := []string{action, "--wol-interface", "LAN0"}
		status := "managed"
		if action == "wol-remove" {
			args = append(args, "--confirm", "WOL-REMOVE")
			status = "removed"
		}
		called := false
		result, code := executeCLI(args, false, prepareCLIRequest,
			func(req privilegedRequest, interactive bool, method string) (privilegedResult, error) {
				called = true
				if req.Action != action || req.SchemaVersion != 2 || req.WOLInterface == nil || *req.WOLInterface != "LAN0" || interactive {
					t.Fatalf("unexpected historical request: %+v", req)
				}
				// Historical WOL requests use schema 2; root replies use schema 1.
				return privilegedResult{SchemaVersion: 1, Operation: action, Status: "passed", WOLStatus: status}, nil
			})
		if code != 0 || !called || result.Hardware != nil || result.PreflightReason != "" {
			t.Fatalf("historical WOL route lost: %+v (%d)", result, code)
		}
	}
}

func TestCLIHardwareRefusalBeforePlannerAndSanitizedObservation(t *testing.T) {
	// This backend cannot produce a plan. The initial board refusal must
	// still be specific rather than falling through to a generic error.
	info, err := fixtureClient(t).inspect()
	if err != nil {
		t.Fatal(err)
	}
	for _, board := range []string{"pi", "unknown", ""} {
		info.Hardware = hardwareFixture(board)
		result, code := executeCLI([]string{"plan", "--action", "upgrade", "--wol-interface", "LAN0"}, false,
			func(o cliOptions) (cliPrepared, error) {
				return cliInstallPreflight(o, apiClient{}, info, false)
			}, nil)
		if code != 1 || result.PreflightReason != "wol_hardware_unavailable" {
			t.Fatalf("initial refusal lost: %+v (%d)", result, code)
		}
	}
	info.Hardware = &installerHardware{Board: "private-board", WakeOnLAN: "private-data", Suspend: "private-data"}
	h := cliObserveHardware(info, "enable")
	raw, err := json.Marshal(h)
	if err != nil || h.Board != "unknown" || h.ObservationReported || h.NewWOLPolicyEligible ||
		strings.Contains(string(raw), "private-") {
		t.Fatalf("invalid hardware observation leaked: %s (%v)", raw, err)
	}
}
