#!/usr/bin/env python3
# Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
# SPDX-License-Identifier: GPL-3.0-only
"""iOS-only preflight for the NinebotDash voice-guidance build tree.

This tree intentionally omits AndroidApp/, so the repository-wide sync_themes.py /
sync_whats_new.py checks (which compare Swift sources against generated Kotlin) cannot pass
here. This script verifies only what an iOS build actually depends on:

  1. Package.swift declares targets whose source directories exist;
  2. every Swift file under Sources/ and iOSApp/ is referenced by the Xcode project;
  3. the voice-guidance invariants hold (single AVAudioSession owner, no removed tiers);
  4. required build inputs (Info.plist, assets, generated catalogues) are present.

Usage: python3 Tools/ios_preflight.py
"""
from __future__ import annotations

import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PBXPROJ = ROOT / "NinebotDash.xcodeproj" / "project.pbxproj"

failures = []
notes = []


def fail(msg):
    failures.append(msg)


def swift_files(rel):
    base = ROOT / rel
    out = []
    if not base.is_dir():
        return out
    for dirpath, _, names in os.walk(base):
        for name in names:
            if name.endswith(".swift"):
                out.append(Path(dirpath) / name)
    return sorted(out)


# 1. Package.swift targets
pkg = ROOT / "Package.swift"
if not pkg.is_file():
    fail("Package.swift is missing (swift build/test cannot run)")
else:
    text = pkg.read_text(encoding="utf-8")
    for required in ("Sources/NinebotDashCore", "Sources/NinebotDashPreview", "Tests/NinebotDashCoreTests"):
        if required not in text:
            fail("Package.swift does not declare " + required)
    if not (ROOT / "Tests" / "NinebotDashCoreTests").is_dir():
        fail("Tests/NinebotDashCoreTests is missing")

# 2. Xcode project coverage
if not PBXPROJ.is_file():
    fail("NinebotDash.xcodeproj/project.pbxproj is missing; run Tools/generate_xcodeproj.py")
else:
    pbx = PBXPROJ.read_text(encoding="utf-8")
    # NinebotDashPreview is a SwiftPM-only CLI (swift run … --self-test); the app target
    # compiles NinebotDashCore + iOSApp, so it is legitimately absent from the project file.
    app_sources = [p for p in swift_files("Sources") if "NinebotDashPreview" not in p.as_posix()]
    for path in app_sources + swift_files("iOSApp"):
        rel = path.relative_to(ROOT).as_posix()
        if rel not in pbx:
            fail("Xcode project does not reference " + rel)

# 3. Voice-guidance invariants
audio_owners = []
for path in swift_files("iOSApp"):
    body = path.read_text(encoding="utf-8", errors="ignore")
    if "AVAudioSession" in body and re.search(r"\.setCategory\(|\.setActive\(", body):
        audio_owners.append(path.name)
if audio_owners != ["AudioSessionCoordinator.swift"]:
    fail("AVAudioSession category/activation must live only in AudioSessionCoordinator.swift; found "
         + repr(audio_owners))

planner = ROOT / "Sources" / "NinebotDashCore" / "Voice" / "VoiceAnnouncementPlanner.swift"
if not planner.is_file():
    fail("Sources/NinebotDashCore/Voice/VoiceAnnouncementPlanner.swift is missing")
else:
    body = planner.read_text(encoding="utf-8")
    if re.search(r"case (oneKm|now)\b", body):
        fail("planner still declares removed v1.1 tiers (oneKm / now); v1.2 is 500/200/50 only")
    if "allCases.reversed()" not in body:
        fail("tier(forMeters:) must search bands in reversed order, else the closest bands are unreachable")
    if "AVFoundation" in body or "UIKit" in body:
        fail("planner must stay free of audio/UI frameworks so swift test can run headless")
    if "func plan(hud: NavigationHUDState, now: TimeInterval)" not in body:
        fail("plan(hud:now:) must take an injected clock for deterministic density tests")

tests = ROOT / "Tests" / "NinebotDashCoreTests" / "VoiceAnnouncementPlannerTests.swift"
if not tests.is_file():
    fail("VoiceAnnouncementPlannerTests.swift is missing")
else:
    count = len(re.findall(r"func test[A-Za-z0-9_]*\(", tests.read_text(encoding="utf-8")))
    notes.append("planner unit tests: " + str(count))
    if count < 26:
        fail("expected at least 26 planner tests, found " + str(count))

# 4. Required build inputs
for rel in (
    "Sources/NinebotDashCore/GeneratedWhatsNew.swift",
    "Sources/NinebotDashCore/GeneratedThemeRegistry.swift",
    "Sources/NinebotDashCore/Resources",
    "iOSApp/Info.plist",
    "iOSApp/Assets.xcassets",
):
    if not (ROOT / rel).exists():
        fail("missing build input: " + rel)

info = ROOT / "iOSApp" / "Info.plist"
if info.is_file():
    plist = info.read_text(encoding="utf-8", errors="ignore")
    for mode in ("<string>location</string>", "<string>audio</string>"):
        if mode not in plist:
            fail("Info.plist is missing UIBackgroundModes entry " + mode)

for note in notes:
    print("[ios_preflight] " + note)

if failures:
    print("[ios_preflight] FAILED:", file=sys.stderr)
    for msg in failures:
        print("  - " + msg, file=sys.stderr)
    sys.exit(1)

print("[ios_preflight] OK: iOS build tree is self-consistent")
