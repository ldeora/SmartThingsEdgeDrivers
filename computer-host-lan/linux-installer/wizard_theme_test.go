package main

import (
	"reflect"
	"strings"
	"testing"

	tea "charm.land/bubbletea/v2"
	"charm.land/huh/v2"
	"charm.land/lipgloss/v2"
)

func TestWizardStages(t *testing.T) {
	for key, want := range map[string]int{
		"welcome": 0, "hub": 1, "hub-address": 1,
		"power": 2, "wol": 2, "network": 2, "review": 3,
		"": -1, "unknown": -1,
	} {
		if got := wizardStage(key); got != want {
			t.Errorf("field %q: stage %d, want %d", key, got, want)
		}
	}
}

func TestWizardThemeMonochromeAndHelpContrast(t *testing.T) {
	plain := lipgloss.NewStyle()
	for _, dark := range []bool{false, true} {
		mono := wizardTheme(true).Theme(dark)
		for _, style := range []lipgloss.Style{
			mono.Focused.Title, mono.Focused.SelectedOption,
			mono.Focused.FocusedButton, mono.Focused.BlurredButton,
			mono.Focused.TextInput.Placeholder, mono.Help.ShortKey,
			mono.Help.ShortDesc, mono.Help.ShortSeparator,
		} {
			if !reflect.DeepEqual(style.GetForeground(), plain.GetForeground()) ||
				!reflect.DeepEqual(style.GetBackground(), plain.GetBackground()) {
				t.Fatal("monochrome wizard contains an explicit color")
			}
		}
		color := wizardTheme(false).Theme(dark)
		for _, style := range []lipgloss.Style{color.Help.ShortKey, color.Help.ShortDesc, color.Help.ShortSeparator} {
			if !reflect.DeepEqual(style.GetBackground(), lipgloss.Color(uiNavy)) {
				t.Fatal("help text lost its matched background")
			}
		}
	}
}

// The terminal may report a light background or never answer the query.
// Neither case should make the dark application panel unreadable.
func TestWizardThemeUsesMatchedColorsRegardlessOfBackgroundReport(t *testing.T) {
	for _, dark := range []bool{false, true} {
		styles := wizardTheme(false).Theme(dark)
		for _, tc := range []struct {
			style lipgloss.Style
			fg    string
			bg    string
		}{
			{styles.Group.Title, uiCyan, uiNavy},
			{styles.Focused.Title, uiCyan, uiNavy},
			{styles.Focused.Description, uiMuted, uiNavy},
			{styles.Blurred.Description, uiMuted, uiNavy},
			{styles.Focused.UnselectedOption, uiText, uiNavy},
			{styles.Focused.SelectedOption, uiSelected, uiHighlight},
			{styles.Blurred.SelectSelector, uiCyan, uiNavy},
			{styles.Focused.TextInput.Text, uiText, uiNavy},
			{styles.Focused.TextInput.Placeholder, uiMuted, uiNavy},
			{styles.Focused.ErrorMessage, uiWarning, uiNavy},
		} {
			if !reflect.DeepEqual(tc.style.GetForeground(), lipgloss.Color(tc.fg)) ||
				!reflect.DeepEqual(tc.style.GetBackground(), lipgloss.Color(tc.bg)) {
				t.Errorf("background report %t: expected paired colors %s on %s", dark, tc.fg, tc.bg)
			}
		}
	}
}

func fixtureWizard(t *testing.T, monochrome bool) (wizardScreen, *liveSelection) {
	t.Helper()
	client := fixtureClient(t)
	ins, err := client.inspect()
	if err != nil {
		t.Fatal(err)
	}
	s := &liveSelection{api: client, inspection: ins, hubChoice: "skip", powerChoice: "keep", wolChoice: "keep"}
	s.recordHubChoice("skip")
	return newWizardScreen(s, false, monochrome), s
}

func TestStyledLiveWizardTracksActualFields(t *testing.T) {
	m, s := fixtureWizard(t, true)
	m.Update(tea.WindowSizeMsg{Width: 110, Height: 40})
	form := m.form
	for i, want := range []string{"welcome", "hub", "power", "wol", "review"} {
		if i > 0 {
			deliverFormMessage(t, form, huh.NextField())
		}
		if key := form.GetFocusedField().GetKey(); key != want {
			t.Fatalf("step %d: field %q, want %q", i, key, want)
		}
		view, fits := m.layout.render(form)
		label := []string{"Welcome", "Hub", "Power & WOL", "Review"}[wizardStage(want)]
		if !fits || !strings.Contains(view, "> "+label) || !strings.Contains(view, "COMPUTER HOST LAN") ||
			!strings.Contains(view, "Ctrl+C Cancel") {
			t.Fatalf("frame lost active field %q:\n%s", want, view)
		}
		if lipgloss.Width(view) > 110 || lipgloss.Height(view) > 40 {
			t.Fatalf("wide layout exceeds terminal: %dx%d", lipgloss.Width(view), lipgloss.Height(view))
		}
	}
	if !strings.Contains(form.View(), "Power control: Keep power control enabled") {
		t.Fatal("styled review lost actual plan")
	}

	// The native Review description must still update after changes.
	s.powerChoice = "disabled"
	deliverFormMessage(t, form, tea.WindowSizeMsg{Width: 110, Height: 40})
	if view := form.View(); !strings.Contains(view, "Power control: Monitoring only (power control off)") ||
		strings.Contains(view, "Power control: Keep power control enabled") {
		t.Fatalf("styled review kept stale plan:\n%s", view)
	}

	m.Update(tea.WindowSizeMsg{Width: 80, Height: 40})
	if view, fits := m.layout.render(form); !fits || strings.Contains(view, "> Review") ||
		!strings.Contains(view, "Review your choices") || lipgloss.Width(view) > 80 {
		t.Fatalf("compact review lost content or retained sidebar:\n%s", view)
	}
	m.Update(tea.WindowSizeMsg{Width: 110, Height: 40})
	if !strings.Contains(form.View(), "> Review") {
		t.Fatal("sidebar did not return after widening")
	}
	deliverFormMessage(t, form, huh.PrevField())
	if form.GetFocusedField().GetKey() != "wol" || !strings.Contains(form.View(), "> Power & WOL") {
		t.Fatal("sidebar did not follow native back navigation")
	}
}

func TestWizardLayoutWidth(t *testing.T) {
	l := &wizardLayout{monochrome: true}
	for _, size := range []int{64, 80, 99, 100, 110, 132} {
		got := l.GroupWidth(nil, nil, size)
		want := min(size, wizardMaxWidth) - 4
		if size >= wizardSidebarMinWidth {
			want -= wizardSidebarWidth + 1
		}
		if got != want || l.width != size {
			t.Errorf("width %d: got %d, want %d", size, got, want)
		}
		if lipgloss.Width(l.sidebarLine(2, 4)) != wizardSidebarWidth {
			t.Fatal("sidebar width changed")
		}
	}
}

func TestWizardFrameResizeAndCancel(t *testing.T) {
	for _, mono := range []bool{false, true} {
		m, _ := fixtureWizard(t, mono)
		m.Update(tea.WindowSizeMsg{Width: 60, Height: 18})
		if view, fits := m.layout.render(m.form); fits || !strings.Contains(view, "60x18") {
			t.Fatal("undersized terminal did not show resize notice")
		}
		m.Update(tea.KeyPressMsg{Code: tea.KeyEnter})
		if m.form.GetFocusedField().GetKey() != "welcome" || m.form.State != huh.StateNormal {
			t.Fatal("invisible page accepted Enter")
		}
		m.Update(tea.WindowSizeMsg{Width: 110, Height: 22})
		if view, fits := m.layout.render(m.form); !fits || lipgloss.Height(view) > 22 ||
			!strings.Contains(view, "Ctrl+C Cancel") {
			t.Fatalf("22-row welcome cannot be displayed:\n%s", view)
		}
		m.Update(tea.WindowSizeMsg{Width: 110, Height: 18})
		m.Update(tea.KeyPressMsg{Code: 'c', Mod: tea.ModCtrl})
		if m.form.State != huh.StateAborted {
			t.Fatal("Ctrl+C cannot cancel an undersized terminal")
		}
	}
}

func TestWizardStandardPagesFitEveryWidth(t *testing.T) {
	for _, tc := range []struct {
		board, power, dropin string
	}{
		{"absent", "keep", "present"},
		{"non_pi", "keep", "present"},
		{"pi", "enabled", "absent"},
		{"pi", "keep", "present"},
		{"unknown", "enabled", "absent"},
		{"unknown", "keep", "present"},
		{"", "enabled", "absent"},
		{"", "keep", "present"},
	} {
		t.Run(tc.board+"_"+tc.power, func(t *testing.T) {
			for _, installing := range []bool{false, true} {
				for _, mono := range []bool{false, true} {
					_, s := fixtureWizard(t, mono)
					s.inspection.Hardware = hardwareFixture(tc.board)
					s.inspection.Installation.Detected = tc.dropin == "present"
					s.inspection.Installation.PowerDropin = tc.dropin
					s.powerChoice = tc.power
					if installing && s.inspection.Installation.Detected && !s.inspection.Hardware.allowsNewWOL() {
						s.requestedAction = "upgrade"
					}
					fields := []string{"welcome", "hub", "power", "review"}
					if s.inspection.Hardware.allowsNewWOL() {
						fields = []string{"welcome", "hub", "power", "wol", "review"}
					}
					if s.skipHubSetup(installing) {
						fields = append(fields[:1], fields[2:]...)
					}
					m := newWizardScreen(s, installing, mono)
					m.Update(tea.WindowSizeMsg{Width: 110, Height: 40})
					for i, field := range fields {
						if i > 0 {
							deliverFormMessage(t, m.form, huh.NextField())
						}
						if got := m.form.GetFocusedField().GetKey(); got != field {
							t.Fatalf("unexpected field %q, want %q", got, field)
						}
						for _, height := range []int{22, 23, 24} {
							for width := 64; width <= 140; width++ {
								m.Update(tea.WindowSizeMsg{Width: width, Height: height})
								view, fits := m.layout.render(m.form)
								if !fits || lipgloss.Width(view) > width || lipgloss.Height(view) > height {
									t.Fatalf("install=%t mono=%t field=%s at %dx%d: %s", installing, mono, field, width, height, view)
								}
								if field == "review" {
									if !s.inspection.Hardware.allowsNewWOL() {
										if !strings.Contains(view, "existing settings unchanged") {
											t.Fatal("review lost WOL preservation disclosure")
										}
										phrase := "Wake and suspend are not confirmed."
										if tc.board == "pi" {
											phrase = "Shutdown is one-way:"
										}
										if !strings.Contains(view, phrase) || !strings.Contains(view, "local") {
											t.Fatalf("review lost shutdown warning at %dx%d: %s", width, height, view)
										}
									}
									// The actual button labels and essential navigation
									// must survive even at the sidebar threshold.
									label := "Finish preview"
									if installing {
										label = "Continue to confirmation"
									}
									for _, want := range []string{label, "Cancel", "Enter", "Shift+Tab back"} {
										if !strings.Contains(view, want) {
											t.Fatalf("review missing %q at %dx%d:\n%s", want, width, height, view)
										}
									}
								}
							}
						}
						m.Update(tea.WindowSizeMsg{Width: 110, Height: 40})
					}
				}
			}
		})
	}
}

func TestWizardReviewDefaultAndExplicitCancel(t *testing.T) {
	for _, installing := range []bool{false, true} {
		for _, cancel := range []bool{false, true} {
			_, s := fixtureWizard(t, true)
			m := newWizardScreen(s, installing, true)
			m.Update(tea.WindowSizeMsg{Width: 100, Height: 24})
			steps := 4
			if s.skipHubSetup(installing) {
				steps--
			}
			for i := 0; i < steps; i++ {
				deliverFormMessage(t, m.form, huh.NextField())
			}
			if m.form.GetFocusedField().GetKey() != "review" || !*m.reviewChoice || s.finished {
				t.Fatal("review default incorrectly represents completed setup")
			}
			if _, fits := m.layout.render(m.form); !fits {
				t.Fatal("review cannot be displayed at sidebar threshold")
			}
			event := tea.KeyPressMsg{Code: tea.KeyEnter}
			if cancel {
				event = tea.KeyPressMsg{Code: 'n', Text: "n"}
			}
			deliverFormMessage(t, m.form, event)
			if m.form.State != huh.StateCompleted || *m.reviewChoice == cancel || s.finished {
				t.Fatalf("unexpected review outcome: install=%t cancel=%t state=%v choice=%t finished=%t",
					installing, cancel, m.form.State, *m.reviewChoice, s.finished)
			}
		}
	}
}

// Both native and framed forms share the same groups. Exercise actual
// focus navigation, including Back from Review over the hidden NIC group.
func TestHardwareAwareWizardNavigation(t *testing.T) {
	for _, board := range []string{"absent", "non_pi", "pi", "unknown", ""} {
		t.Run(board, func(t *testing.T) {
			_, s := fixtureWizard(t, true)
			s.inspection.Installation.Detected = false
			s.inspection.Installation.PowerDropin = "absent"
			s.inspection.Hardware = nil
			if board != "" {
				capability := "unknown"
				if board == "pi" {
					capability = "unsupported"
				}
				s.inspection.Hardware = &installerHardware{Board: board, WakeOnLAN: capability, Suspend: capability}
			}
			s.powerChoice = "enabled"
			m := newWizardScreen(s, true, true)
			m.Update(tea.WindowSizeMsg{Width: 110, Height: 40})
			for _, want := range []string{"hub", "power"} {
				deliverFormMessage(t, m.form, huh.NextField())
				if got := m.form.GetFocusedField().GetKey(); got != want {
					t.Fatalf("got %s, want %s", got, want)
				}
			}
			allowed := board == "absent" || board == "non_pi"
			powerView, fits := m.layout.render(m.form)
			if !fits || strings.Contains(powerView, "Shutdown is one-way") != (board == "pi") {
				t.Fatal(powerView)
			}
			if strings.Contains(powerView, "> Power & WOL") != allowed ||
				(!allowed && !strings.Contains(powerView, "> Power")) {
				t.Fatal("incorrect active sidebar label: " + powerView)
			}
			if !allowed && strings.Contains(powerView, "Allow shutdown, restart and suspend") {
				t.Fatal("unsupported or unconfirmed action advertised")
			}
			deliverFormMessage(t, m.form, huh.NextField())
			if allowed {
				if m.form.GetFocusedField().GetKey() != "wol" {
					t.Fatal("PC WOL field lost")
				}
				deliverFormMessage(t, m.form, huh.NextField())
			}
			if m.form.GetFocusedField().GetKey() != "review" {
				t.Fatal("Review not reached")
			}
			review := s.installPreview()
			if !allowed && (!strings.Contains(review, s.inspection.Hardware.powerWarning()) ||
				!strings.Contains(review, s.inspection.Hardware.wolUnavailable())) {
				t.Fatal(review)
			}
			if !allowed && strings.Contains(review, "Allow shutdown, restart and suspend") {
				t.Fatal(review)
			}
			deliverFormMessage(t, m.form, huh.PrevField())
			want := "power"
			if allowed {
				want = "wol"
			}
			if m.form.GetFocusedField().GetKey() != want {
				t.Fatal("Back reached a hidden field")
			}
		})
	}
}

func TestUpgradeWizardOmitsHubRegardlessOfDiscovery(t *testing.T) {
	for _, board := range []string{"pi", "non_pi"} {
		for _, hubs := range [][]discoveredHub{nil, {{IPv4: "192.168.1.10", Port: 80}}} {
			_, s := fixtureWizard(t, true)
			s.inspection.Hardware = hardwareFixture(board)
			s.hubs = hubs
			s.hubChoice = defaultHubChoice(hubs)
			m := newWizardScreen(s, true, true)
			m.Update(tea.WindowSizeMsg{Width: 110, Height: 40})
			deliverFormMessage(t, m.form, huh.NextField())
			if m.form.GetFocusedField().GetKey() != "power" {
				t.Fatal("upgrade asked for hub instead of power")
			}
			view, fits := m.layout.render(m.form)
			if !fits || !strings.Contains(view, "Step 2 of 3") || strings.Contains(view, "SmartThings hub") {
				t.Fatalf("unexpected upgrade page: %s", view)
			}
			deliverFormMessage(t, m.form, huh.PrevField())
			if m.form.GetFocusedField().GetKey() != "welcome" {
				t.Fatal("back navigation entered skipped hub page")
			}
			if s.selectedHub() != "Keep existing setup" {
				t.Fatal("review must disclose retained setup without claiming discovered IP")
			}
		}
	}
}
