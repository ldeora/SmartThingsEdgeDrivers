package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
)

const cliUsage = `Computer Host LAN — noninteractive installer

Usage:
  installer cli plan --action install|upgrade|repair [--power preserve|enable|disable] [--wol keep|configure|leave] [--wol-interface IFNAME]
  installer cli install   --confirm INSTALL   [--power preserve|enable|disable] [--wol keep|configure|leave] [--wol-interface IFNAME] [--elevation auto|sudo|doas|run0]
  installer cli upgrade   --confirm UPGRADE   [same options]
  installer cli repair    --confirm REPAIR    [same options]
  installer cli uninstall --confirm UNINSTALL [--elevation auto|sudo|doas|run0]
  installer cli recover   --confirm RECOVER   [--elevation auto|sudo|doas|run0]
  installer cli status                         [--elevation auto|sudo|doas|run0]
  installer cli backups                        [--elevation auto|sudo|doas|run0]
  installer cli restore --backup NAME --backup-digest DIGEST --confirm RESTORE [--elevation auto|sudo|doas|run0]
  installer cli wol-check  --wol-interface IFNAME [--elevation auto|sudo|doas|run0]
  installer cli wol-remove --confirm WOL-REMOVE --wol-interface IFNAME [--elevation auto|sudo|doas|run0]

Plan is unprivileged and never requests authorization. For other commands,
run as an ordinary user with preauthorized administrator access; no password
prompts or provider retries. No hub discovery, pairing or firewall changes.
For persistent WOL, first run plan --wol configure --wol-interface IFNAME,
then pass its wol_policy.digest as --wol-plan-digest to install/upgrade/repair.
Keep/leave preserve network policy. A bare --wol-interface pins the interface only.
New WOL settings are unavailable on Raspberry Pi or inconclusive board evidence.
Saved installer-owned WOL can still be checked or removed with wol-check/wol-remove.
For plan/install/upgrade/repair only, review preflight_hardware and its optional
shutdown_warning before enabling/preserving power. These are unprivileged
observations, not proof of wake support or authorization.
A hardware refusal returns preflight_failed with preflight_reason wol_hardware_unavailable.
To reinstall over retained rc.2 state, review cli plan --action install,
then use cli install --confirm REUSE (not INSTALL). No credential is reset.
Review cli backups before restoring a local backup. Restore preserves the current
identity and key, and creates a new recovery snapshot. It may install older code.
Status/recovery use the existing protected helper.
Use only a trusted, version-matched release executable. Current release packages
are unsigned; verify the published SHA-256 checksum before execution.
A matching checksum verifies integrity, not publisher identity.
Except for --help, stdout contains a single JSON result.
Exit: 0 completed, 1 failed/unknown, 2 invalid invocation,
      3 outstanding transaction or cleanup required.
`

type cliOptions struct {
	action       string
	target       string
	power        string
	nic          string
	wol          string
	wolDigest    string
	elevation    string
	reuse        bool
	backup       string
	backupDigest string
}

func (o cliOptions) isInstall() bool {
	return o.action == "install" || o.action == "upgrade" || o.action == "repair"
}

// No flag aliases, implicit confirmation, repeated options, positional
// arguments or option-value guessing. Each option consumes exactly one value.
func parseCLI(args []string) (cliOptions, error) {
	o := cliOptions{power: "preserve", elevation: "auto"}
	invalid := errors.New("invalid CLI invocation")
	if len(args) == 0 {
		return cliOptions{}, invalid
	}
	o.action = args[0]
	switch o.action {
	case "install", "upgrade", "repair", "uninstall", "recover", "status", "plan", "wol-check", "wol-remove", "backups", "restore":
	default:
		return cliOptions{}, invalid
	}
	seen := make(map[string]bool)
	confirm := ""
	for i := 1; i < len(args); i += 2 {
		name := args[i]
		if seen[name] || i+1 >= len(args) {
			return cliOptions{}, invalid
		}
		seen[name] = true
		value := args[i+1]
		switch name {
		case "--confirm":
			confirm = value
		case "--backup":
			if o.action != "restore" || !backupNamePattern.MatchString(value) {
				return cliOptions{}, invalid
			}
			o.backup = value
		case "--backup-digest":
			if o.action != "restore" || !wolDigestPattern.MatchString(value) {
				return cliOptions{}, invalid
			}
			o.backupDigest = value
		case "--action":
			if o.action != "plan" || (value != "install" && value != "upgrade" && value != "repair") {
				return cliOptions{}, invalid
			}
			o.target = value
		case "--elevation":
			if o.action == "plan" {
				return cliOptions{}, invalid
			}
			switch value {
			case "auto", "sudo", "doas", "run0":
				o.elevation = value
			default:
				return cliOptions{}, invalid
			}
		case "--power":
			if (!o.isInstall() && o.action != "plan") || (value != "preserve" && value != "enable" && value != "disable") {
				return cliOptions{}, invalid
			}
			o.power = value
		case "--wol":
			if (!o.isInstall() && o.action != "plan") || (value != "keep" && value != "configure" && value != "leave") {
				return cliOptions{}, invalid
			}
			o.wol = value
		case "--wol-plan-digest":
			if !o.isInstall() || !wolDigestPattern.MatchString(value) {
				return cliOptions{}, invalid
			}
			o.wolDigest = value
		case "--wol-interface":
			if (!o.isInstall() && o.action != "plan" && o.action != "wol-check" && o.action != "wol-remove") || validNICName(value) != nil {
				return cliOptions{}, invalid
			}
			o.nic = value
		default:
			return cliOptions{}, invalid
		}
	}
	if (o.wol == "configure" && (!wiredNICName(o.nic) || (o.action != "plan" && o.wolDigest == ""))) ||
		(o.wol != "configure" && o.wolDigest != "") ||
		((o.wol == "keep" || o.wol == "leave") && o.nic != "") ||
		((o.action == "wol-check" || o.action == "wol-remove") && !wiredNICName(o.nic)) {
		return cliOptions{}, invalid
	}
	if o.action == "restore" && (o.backup == "" || o.backupDigest == "") {
		return cliOptions{}, invalid
	}
	if o.action == "plan" {
		if !seen["--action"] || seen["--confirm"] {
			return cliOptions{}, invalid
		}
	} else if o.action == "status" || o.action == "wol-check" || o.action == "backups" {
		if seen["--confirm"] {
			return cliOptions{}, invalid
		}
	} else if o.action == "install" && confirm == "REUSE" {
		o.reuse = true
	} else if !seen["--confirm"] || confirm != strings.ToUpper(o.action) {
		return cliOptions{}, invalid
	}
	return o, nil
}

// Reuse the interactive installer's exact read-only preflight and request
// validation, without constructing a wizard or browsing for hub candidates.
// The explicit operation is never silently converted into another action.
func cliInstallRequest(o cliOptions, api apiClient, info apiInspect) (privilegedRequest, error) {
	prepared, err := cliInstallPreflight(o, api, info, false)
	return prepared.request, err
}

// Fixed public enums only: do not copy the optional reported model or
// subprocess diagnostics into script output. The observation is preflight
// evidence, not a protected result or proof of electrical wake.
type cliHardwareObservation struct {
	Board                string `json:"board"`
	ObservationReported  bool   `json:"observation_reported"`
	WakeOnLAN            string `json:"wake_on_lan"`
	Suspend              string `json:"suspend"`
	NewWOLPolicyEligible bool   `json:"new_wol_policy_eligible"`
	ShutdownWarning      string `json:"shutdown_warning,omitempty"`
}

func cliObserveHardware(info apiInspect, power string) *cliHardwareObservation {
	h := info.Hardware
	if !h.valid() {
		h = nil
	}
	out := &cliHardwareObservation{Board: "unknown", WakeOnLAN: "unknown", Suspend: "unknown"}
	if h != nil {
		out.Board, out.WakeOnLAN, out.Suspend = h.Board, h.WakeOnLAN, h.Suspend
		out.ObservationReported = true
		out.NewWOLPolicyEligible = h.allowsNewWOL()
	}
	if power == "enable" || (power == "preserve" && info.Installation.PowerDropin == "present") {
		out.ShutdownWarning = h.powerWarning()
	}
	return out
}

type cliPrepared struct {
	request  privilegedRequest
	plan     *apiPlan
	network  *networkObservation
	checks   []apiCheck
	hardware *cliHardwareObservation
}

type cliResult struct {
	privilegedResult
	PlannedAction   string                  `json:"planned_action,omitempty"`
	Plan            *apiPlan                `json:"plan,omitempty"`
	Network         *networkObservation     `json:"preflight_network,omitempty"`
	Onboarding      string                  `json:"onboarding,omitempty"`
	Checks          []apiCheck              `json:"checks,omitempty"`
	Hardware        *cliHardwareObservation `json:"preflight_hardware,omitempty"`
	PreflightReason string                  `json:"preflight_reason,omitempty"`
}

func cliInstallPreflight(o cliOptions, api apiClient, info apiInspect, firewallActive bool) (cliPrepared, error) {
	prepared := cliPrepared{checks: preflightChecks(info), hardware: cliObserveHardware(info, o.power)}
	if len(prepared.checks) == 0 {
		return prepared, errors.New("invalid preflight checks")
	}
	isPreview := o.action == "plan"
	if isPreview {
		o.action = o.target
	}
	if !o.isInstall() || (o.action == "install") == info.Installation.Detected {
		return prepared, errors.New("requested action does not match observed installation")
	}
	s := &liveSelection{
		api: api, inspection: info, powerChoice: "keep", wolChoice: "keep",
	}
	switch o.power {
	case "enable":
		s.powerChoice = "enabled"
	case "disable":
		s.powerChoice = "disabled"
	case "preserve":
	default:
		return prepared, errors.New("invalid power setting")
	}
	if (o.nic != "" || o.wol == "configure") && !prepared.hardware.NewWOLPolicyEligible {
		return prepared, apiError{"wol_hardware_unavailable"}
	}
	if o.nic != "" {
		s.wolChoice, s.wolNIC = "pin", o.nic
	}
	if o.wol == "configure" {
		s.wolChoice = "configure"
	}
	req, err := approvedRootRequest(s)
	if err != nil {
		return prepared, err
	}
	if !isPreview && o.reuse != req.ReuseRetained {
		return prepared, errors.New("retained state requires a reviewed plan and explicit --confirm REUSE")
	}
	if o.wol == "configure" && !isPreview && req.WOLPlanDigest != o.wolDigest {
		return prepared, errors.New("WOL plan changed; run plan again before confirming")
	}
	if o.action == "repair" && req.Action == "upgrade" {
		req.Action = "repair"
	}
	if req.Action != o.action {
		return prepared, errors.New("requested action mismatch")
	}
	if err := req.validate(); err != nil {
		return prepared, err
	}
	plan, err := s.currentPlan()
	if err != nil {
		return prepared, err
	}
	network := observeNetwork(info, firewallActive)
	prepared.request, prepared.plan, prepared.network = req, &plan, &network
	return prepared, nil
}

func prepareCLIRequest(o cliOptions) (cliPrepared, error) {
	if !o.isInstall() && o.action != "plan" {
		version := 1
		if o.action == "uninstall" || o.action == "wol-check" || o.action == "wol-remove" || o.action == "backups" || o.action == "restore" {
			version = 2
		}
		req := privilegedRequest{SchemaVersion: version, Action: o.action, Backup: o.backup, BackupDigest: o.backupDigest}
		if o.action == "wol-check" || o.action == "wol-remove" {
			req.WOLInterface = &o.nic
		}
		return cliPrepared{request: req}, req.validate()
	}
	path, cleanup, err := makeEmbeddedReadOnlyAPI()
	if err != nil {
		return cliPrepared{}, err
	}
	defer cleanup()
	api, err := newReadOnlyAPIClient(path, true)
	if err != nil {
		return cliPrepared{}, err
	}
	info, err := api.inspect()
	if err != nil {
		return cliPrepared{}, err
	}
	return cliInstallPreflight(o, api, info, firewalldRunning())
}

func cliFailure(action, code string) cliResult {
	return cliResult{privilegedResult: privilegedResult{
		SchemaVersion: 1, Operation: action, Status: "error", ErrorCode: code,
	}}
}

// Dependency injection is only for unprivileged tests. The real entry
// always uses the embedded inspector and existing authorized bootstrap.
func executeCLI(args []string, root bool,
	prepare func(cliOptions) (cliPrepared, error),
	authorize func(privilegedRequest, bool, string) (privilegedResult, error),
) (cliResult, int) {
	o, err := parseCLI(args)
	if err != nil {
		return cliFailure("", "invalid_cli_arguments"), 2
	}
	if root {
		return cliFailure(o.action, "run_as_normal_user"), 2
	}
	prepared, err := prepare(o)
	req := prepared.request
	wantAction := o.action
	if o.action == "plan" {
		wantAction = o.target
	}
	if err != nil || req.Action != wantAction || req.validate() != nil {
		result := cliFailure(o.action, "preflight_failed")
		result.Checks = prepared.checks
		result.Hardware = prepared.hardware
		if errors.Is(err, apiError{"wol_hardware_unavailable"}) {
			result.PreflightReason = "wol_hardware_unavailable"
		}
		if o.action == "plan" {
			result.PlannedAction = wantAction
		}
		return result, 1
	}
	if o.action == "plan" {
		if prepared.plan == nil || prepared.network == nil {
			return cliFailure(o.action, "preflight_failed"), 1
		}
		return cliResult{
			privilegedResult: privilegedResult{
				SchemaVersion: 1, Operation: "plan", Status: "planned",
				PrivilegedTransactionState: "unknown", IdentityPreserved: "not_verified",
			},
			PlannedAction: wantAction, Plan: prepared.plan, Network: prepared.network,
			Checks: prepared.checks, Hardware: prepared.hardware,
		}, 0
	}
	// A CLI request is noninteractive even if stdout/stdin happen to be
	// attached to a terminal. Never invoke su or a password prompt.
	reply, err := authorize(req, false, o.elevation)
	var unavailable *authorizationUnavailableError
	if errors.As(err, &unavailable) {
		return cliFailure(o.action, "authorization_unavailable"), 1
	}
	// Reuse the existing fixed-enum result checks before re-encoding. Do
	// not relay raw subprocess diagnostics or unknown response fields.
	raw, marshalErr := json.Marshal(reply)
	safe, decodeErr := validatedPrivilegedReply(raw, o.action)
	if marshalErr != nil || decodeErr != nil || (err != nil && safe.Status != "error") {
		// A lost response is not evidence that no mutation occurred.
		return cliFailure(o.action, "outcome_unknown"), 1
	}
	result := cliResult{privilegedResult: safe, Network: prepared.network, Checks: prepared.checks, Hardware: prepared.hardware}
	if safe.Status == "error" {
		if safe.ErrorCode == "recovery_required" || safe.ErrorCode == "recovery_helper_missing" ||
			(safe.ErrorCode == "unsafe_managed_parent" && safe.PrivilegedTransactionState == "recovery_required") {
			return result, 3
		}
		return result, 1
	}
	if o.isInstall() || o.action == "restore" {
		result.Onboarding = onboardingMode(safe)
	}
	if strings.HasSuffix(safe.Status, "_cleanup_required") {
		return result, 3
	}
	if o.action == "status" {
		switch safe.PrivilegedTransactionState {
		case "none":
			return result, 0
		case "in_progress", "incomplete", "recovery_required":
			return result, 3
		default:
			// A successful status envelope without a state is not
			// evidence that there is no outstanding transaction.
			return cliFailure(o.action, "outcome_unknown"), 1
		}
	}
	return result, 0
}

func runCLI(args []string, out io.Writer) int {
	if len(args) == 1 && (args[0] == "--help" || args[0] == "-h") {
		if _, err := fmt.Fprint(out, cliUsage); err != nil {
			return 1
		}
		return 0
	}
	result, code := executeCLI(args, os.Getuid() == 0 || os.Geteuid() == 0,
		prepareCLIRequest, executeAuthorizedBootstrap)
	if err := json.NewEncoder(out).Encode(result); err != nil {
		return 1
	}
	return code
}
