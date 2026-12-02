package main

import (
	"os"
	"path/filepath"
	"strings"
)

// Keep this fixed parent set aligned with install_core.MANAGED_PATHS.
// Include optional drop-in and Avahi paths: missing directories are allowed,
// but an existing unsafe parent is not an acceptable managed layout.
var managedFileParents = [...]string{
	"opt/linux-host-agent",
	"etc/systemd/system",
	"etc/systemd/system/linux-host-agent.service.d",
	"etc/avahi/services",
}

func managedParentAction(action string) bool {
	switch action {
	case "install", "upgrade", "repair", "uninstall", "restore":
		return true
	}
	return false
}

// Only the production caller passes "/" and root UID. Test fixtures start
// at a private temporary root, not its unrelated /tmp ancestors.
// Check each existing component before inspecting its child. A missing
// component beneath a verified ancestor can be created by the engine later.
// No chmod, mkdir, link following or mutation here.
func verifyManagedParents(root string, uid int) error {
	if err := protectedPath(root, uid, true); err != nil {
		return errUnsafeManagedParent
	}
	for _, relative := range managedFileParents {
		current := root
		for _, component := range strings.Split(relative, "/") {
			current = filepath.Join(current, component)
			err := protectedPath(current, uid, true)
			if os.IsNotExist(err) {
				break
			}
			if err != nil {
				return errUnsafeManagedParent
			}
		}
	}
	return nil
}
