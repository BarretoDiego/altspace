# SPDX-License-Identifier: GPL-3.0-or-later
#
# dmgbuild settings for the AltSpace disk image; tools/make-dmg.sh passes the -D defines.
# dmgbuild writes the window layout straight into the image's .DS_Store, so no Finder or
# AppleScript is involved and this runs headless on CI.
#
# Icon positions are the icon centers in points from the window's top-left, and must match the
# slots drawn by tools/make-dmg-background.swift (Layout).
import os.path

app = defines["app"]  # noqa: F821 (dmgbuild injects `defines`)
app_name = os.path.basename(app)

format = defines.get("format", "ULFO")  # noqa: F821  lzfse; macOS 10.11+
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
# No hide_extensions: it writes Finder info onto the bundle, which breaks `codesign --verify
# --strict` ("detritus") once the app is copied out. Finder hides ".app" by default anyway.

icon = defines.get("volume_icon") or None  # noqa: F821
background = defines["background"]  # noqa: F821  name.png; name@2x.png beside it is used for Retina

window_rect = ((200, 160), (640, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False
include_icon_view_settings = True
include_list_view_settings = False

arrange_by = None
icon_size = 112
text_size = 13
label_pos = "bottom"
icon_locations = {
    app_name: (160, 196),
    "Applications": (480, 196),
}
