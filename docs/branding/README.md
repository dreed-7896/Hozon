# Hozon app icon

Master artwork: `icon.png` (1024 × 1024, opaque RGB): a green (`#618532`) card with a black
download arrow in front of two cream (`#E8E2D4`) cards, on black. The green is also the app's
accent color (`AccentColor` in the app and widget asset catalogs).

It is used as is for the app icon
(`iTorrent/Core/Assets/Assets.xcassets/AppIcons/AppIcon.appiconset/Hozon.png`) and the source
listing, and with rounded corners for the launch screen logo
(`iTorrent/Core/Assets/Assets.xcassets/DownloaderLogo.imageset`, 256 pt at 1x, 2x and 3x).

Each accent preset in Settings has a copy with the card in that color (the iOS dark-mode system
color), `AppIcon-Blue` … `AppIcon-Cyan`, made by `recolor_icons.py`. Picking a preset switches to
its icon; the default green and custom colors use the main icon.
