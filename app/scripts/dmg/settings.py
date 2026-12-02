# dmgbuild settings: how Hark's DMG window looks when someone opens it.
# Used by scripts/make-dmg.sh; paths are relative to the app/ folder.
# Icon positions are the icon centers, in points from the window's top-left, and line up
# with background.html (the arrow runs between x 288 and 368 at y 205).
import os.path

application = defines.get("app", "build/Hark.app")  # noqa: F821 (dmgbuild provides `defines`)
appname = os.path.basename(application)

format = "UDZO"           # compressed, read-only
filesystem = "HFS+"
files = [application]
symlinks = {"Applications": "/Applications"}
# No hide_extensions: it sets a Finder flag on Hark.app that breaks its code signature
# (notarization rejects it). Finder hides ".app" by default anyway.

icon = "Resources/AppIcon.icns"        # the mounted disk shows Hark's icon
background = "scripts/dmg/background.tiff"

# A plain, fixed window: no toolbar, sidebar, path or status bar.
window_rect = ((200, 160), (660, 400))
default_view = "icon-view"
show_toolbar = False
show_sidebar = False
show_pathbar = False
show_status_bar = False
show_tab_view = False
show_icon_preview = False

icon_size = 128
text_size = 13
label_pos = "bottom"
arrange_by = None
icon_locations = {
    appname: (190, 205),
    "Applications": (470, 205),
}
