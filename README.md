# Compact Notifications

A lightweight notification replacement and bar history center for [Omarchy](https://omarchy.org) Quattro (`omarchy-shell`).

<p align="center">
  <img src="preview.png" alt="Compact Notifications preview" width="800">
</p>

## What it changes

- **Compact toast width**: Toasts stay slim (`276px` default, `320px` max) instead of stretching across the top-right of the screen.
- **Always-visible, easy-to-click close button**: Every toast shows a comfortably sized `24×24` close button immediately—no hovering around hunting for a tiny `✕`. Right-clicking or middle-clicking a toast also dismisses it instantly.
- **3-second auto-dismiss for every notification**: Every notification (low, normal, critical, or sticky) automatically clears after 3 seconds with a subtle bottom countdown bar and moves straight into your history.
- **Notification bell icon & history panel in the bar**: Adds a bell icon alongside your system icons in the right bar section.
  - **Left-click**: Open the notification history panel (newest first, with per-item remove, **Clear all**, and click-to-focus).
  - **Right-click**: Toggle Do Not Disturb.
  - **Middle-click**: Clear all notification history.
  - Unread badge (`󱅫`) lights up when new notifications arrive and resets as soon as you open the panel.

## Requirements & dependencies

- Omarchy Quattro (`omarchy-shell` / Quickshell, Hyprland)
- Nerd Font glyphs (bundled with Omarchy)
- Optional: `wl-clipboard` (`wl-copy` / `wl-paste`, bundled with Omarchy) for one-click verification code copying
- No root privileges, external daemons, or extra packages required.

## Installation

```bash
omarchy plugin add https://github.com/awais-ashfaq/omarchy-compact-notifications.git --enable
```

Enabling the plugin automatically puts the notification bell in the `right` bar section and replaces the built-in `omarchy.notifications` service. All existing Omarchy notification keybindings, DND indicator, and `~/.local/state/omarchy/notifications/` history storage continue working seamlessly.

To place the bell widget in a different bar section:

```bash
omarchy bar move io.github.awais-ashfaq.compact-notifications --section right
```

## Removal

```bash
omarchy plugin disable io.github.awais-ashfaq.compact-notifications
omarchy plugin remove io.github.awais-ashfaq.compact-notifications
```

Disabling the plugin automatically restores Omarchy's built-in `omarchy.notifications` service.

## License

[MIT](LICENSE)
