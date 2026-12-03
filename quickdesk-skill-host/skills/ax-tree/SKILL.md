---
name: ax-tree
description: "Read the native accessibility tree of a focused window on a remote Mac."
metadata:
  openclaw:
    os: ["darwin"]
    install:
      - id: binary
        kind: binary
        package: "ax-tree"
---

# ax-tree

`get_accessibility_tree` reads the focused window of the frontmost application on a Mac; an optional exact application name or bundle ID selects another running app's focused or main window. Each node has an ID and an optional parent ID within the current snapshot. The tool omits editable values and redacts secure fields. Use screenshots for custom-drawn content and for visual context. The remote Mac needs macOS Accessibility permission for QuickDesk.
