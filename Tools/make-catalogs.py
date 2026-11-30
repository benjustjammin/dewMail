#!/usr/bin/env python3
"""Turns rendered icons into the apps' asset catalogs: the Mac app icon (all sizes), the iOS icon and its alternates,
and the picker previews (also the Mac's Dock icons).

    python3 Tools/make-icons.py
    swiftc -O -o /tmp/render-icon Tools/render-icon.swift
    for n in AppIcon AppIcon-Ink AppIcon-HaloLight AppIcon-HaloDark AppIcon-SpectrumLight AppIcon-SpectrumDark; do /tmp/render-icon Tools/$n.svg /tmp/dmicons/$n; done
    python3 Tools/make-catalogs.py /tmp/dmicons
"""
import json, os, shutil, subprocess, sys

src = sys.argv[1] if len(sys.argv) > 1 else "/tmp/dmicons"
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
names = {"Classic": "AppIcon", "Ink": "AppIcon-Ink", "HaloLight": "AppIcon-HaloLight", "HaloDark": "AppIcon-HaloDark",
         "SpectrumLight": "AppIcon-SpectrumLight", "SpectrumDark": "AppIcon-SpectrumDark"}
info = {"info": {"author": "xcode", "version": 1}}

def resize(source, size, out):
    subprocess.run(["sips", "-z", str(size), str(size), source, "--out", out], check=True, capture_output=True)

for platform in ["macOS", "iOS"]:
    catalog = os.path.join(root, platform, "Assets.xcassets")
    shutil.rmtree(catalog, ignore_errors=True)
    os.makedirs(catalog)
    json.dump(info, open(f"{catalog}/Contents.json", "w"))
    for choice, name in names.items():
        folder = f"{catalog}/AppIconPreview-{choice}.imageset"
        os.makedirs(folder)
        resize(f"{src}/{name}/icon-mac.png", 512, f"{folder}/preview.png")
        json.dump({"images": [{"idiom": "universal", "filename": "preview.png"}], **info}, open(f"{folder}/Contents.json", "w"))
    if platform == "macOS":
        folder, images = f"{catalog}/AppIcon.appiconset", []
        os.makedirs(folder)
        for size in [16, 32, 128, 256, 512]:
            for scale in [1, 2]:
                file = f"icon_{size}x{size}@{scale}x.png"
                resize(f"{src}/AppIcon/icon-mac.png", size * scale, f"{folder}/{file}")
                images.append({"idiom": "mac", "size": f"{size}x{size}", "scale": f"{scale}x", "filename": file})
        json.dump({"images": images, **info}, open(f"{folder}/Contents.json", "w"))
    else:
        for choice, name in names.items():
            folder = f"{catalog}/{name}.appiconset"
            os.makedirs(folder)
            resize(f"{src}/{name}/icon-ios.png", 1024, f"{folder}/icon-1024.png")
            json.dump({"images": [{"idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": "icon-1024.png"}], **info},
                      open(f"{folder}/Contents.json", "w"))
print("Asset catalogs updated")
