"""Write the Finder layout of the disk image's window: no toolbar, the background picture, two big icons.

    dmg-layout.py <mounted volume> <output DS_Store>

Used by make-dmg-layout.sh. Needs the ds_store and mac_alias packages.
"""
import os
import sys

from ds_store import DSStore
from mac_alias import (
    Alias,
    Bookmark,
    kBookmarkCNIDPath,
    kBookmarkContainingFolder,
    kBookmarkPath,
    kBookmarkUID,
    kBookmarkUserName,
    kBookmarkWasFileReference,
    kBookmarkCreationOptions,
)

WIDTH, HEIGHT = 680, 440  # as in dmg-background.swift
TITLE_BAR = 32
ICONS = {"Bifold.app": (170, 186), "Applications": (510, 186)}
HIDDEN = {".background.tiff": (170, 900), ".DS_Store": (510, 900)}  # out of sight for people who show hidden files

volume, output = sys.argv[1:]
picture = os.path.join(volume, ".background.tiff")
if os.path.exists(output):
    os.remove(output)

# Finder finds the picture by the bookmark, older versions by the alias. macOS wants the bookmark's path to start
# at the root, mac_alias starts it at the volume. (A bookmark made by macOS itself would work too, but it tells
# everybody the name and place of the image on the computer where it was made.)
bookmark = Bookmark.for_file(picture)
fields = bookmark.tocs[0][1]
fields[kBookmarkPath] = [part for part in picture.split("/") if part]
fields[kBookmarkCNIDPath] = [os.stat(p).st_ino for p in ("/Volumes", volume, picture)]
for key in (kBookmarkContainingFolder, kBookmarkUserName, kBookmarkUID, kBookmarkWasFileReference, kBookmarkCreationOptions):
    fields.pop(key, None)

with DSStore.open(output, "w+") as d:
    d["."]["vSrn"] = ("long", 1)
    d["."]["bwsp"] = {
        "WindowBounds": "{{200, 200}, {%d, %d}}" % (WIDTH, HEIGHT + TITLE_BAR),
        "ShowStatusBar": False,
        "ShowPathbar": False,
        "ShowTabView": False,
        "ShowToolbar": False,
        "ShowSidebar": False,
        "ContainerShowSidebar": False,
        "PreviewPaneVisibility": False,
        "SidebarWidth": 180,
    }
    d["."]["icvp"] = {
        "viewOptionsVersion": 1,
        "backgroundType": 2,
        "backgroundImageAlias": Alias.for_file(picture).to_bytes(),
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "arrangeBy": "none",
        "showIconPreview": False,
        "showItemInfo": False,
        "labelOnBottom": True,
        "textSize": 13.0,
        "iconSize": 112.0,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
    }
    d["."]["pBBk"] = bookmark
    d["."]["icvl"] = (b"type", b"icnv")
    for name, position in {**ICONS, **HIDDEN}.items():
        d[name]["Iloc"] = position
