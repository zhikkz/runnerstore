#!/usr/bin/env python3
"""Property-list edits for packaging LiveContainer+SideStore+iCTRL.

Usage:
  plist_edit.py ictrl     <LiveContainer.app>
  plist_edit.py sidestore <LiveContainer.app>
  plist_edit.py runner    <iCTRLUITests-Runner.app>
  plist_edit.py set       <file.plist> KEY=VALUE [KEY=VALUE ...]

Every list edit appends (and skips values already present), so the order of
the steps doesn't matter and CFBundleURLTypes[0] stays LiveContainer's own
scheme, which LiveContainer reads as "its" URL scheme at launch.
"""
import os
import plistlib
import sys


def load(path):
    with open(path, "rb") as f:
        raw = f.read()
    fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
    return plistlib.loads(raw), fmt


def save(path, data, fmt):
    with open(path, "wb") as f:
        plistlib.dump(data, f, fmt=fmt)


def append_unique(data, key, value):
    values = data.setdefault(key, [])
    if value not in values:
        values.append(value)


def add_url_scheme(data, name, scheme):
    types = data.setdefault("CFBundleURLTypes", [])
    for entry in types:
        if scheme in entry.get("CFBundleURLSchemes", []):
            return
    types.append({"CFBundleURLName": name, "CFBundleURLSchemes": [scheme]})


def ictrl(app):
    """Keys the built-in iCTRL runner needs from the app it runs in."""
    path = app + "/Info.plist"
    data, fmt = load(path)
    # ictrl://start?callback=... from the iCTRL app or an agent, and the
    # runner waking itself, must reach this app.
    add_url_scheme(data, "com.kdt.livecontainer.ictrlurlscheme", "ictrl")
    # Xcode's XCTRunner declares it: a UI test runner keeps running in the
    # background while the app it drives is in front.
    append_unique(data, "UIBackgroundModes", "continuous")
    # Nearby discovery advertises _ictrl._tcp, which fails with NoAuth
    # unless the app declares the type.
    append_unique(data, "NSBonjourServices", "_ictrl._tcp")
    save(path, data, fmt)


def sidestore(app):
    """Same keys as LiveContainer's own .github/build_github.sh adds."""
    path = app + "/Info.plist"
    data, fmt = load(path)
    append_unique(data, "ALTAppGroups", "group.com.SideStore.SideStore")
    add_url_scheme(data, "com.kdt.livecontainer.sidestoreurlscheme", "sidestore")
    add_url_scheme(data, "com.kdt.livecontainer.sidestorebackupurlscheme", "sidestore-com.kdt.livecontainer")
    for intent in ("RefreshAllIntent", "ViewAppIntent"):
        append_unique(data, "INIntentsSupported", intent)
        append_unique(data, "NSUserActivityTypes", intent)
    save(path, data, fmt)

    settings = app + "/Settings.bundle/Root.plist"
    data, fmt = load(settings)
    specifiers = data.setdefault("PreferenceSpecifiers", [])
    if not any(s.get("Key") == "LCOpenSideStore" for s in specifiers):
        specifiers.append({
            "Type": "PSToggleSwitchSpecifier",
            "Title": "Open SideStore",
            "Key": "LCOpenSideStore",
            "DefaultValue": False,
        })
    save(settings, data, fmt)


def runner(runner_app):
    """What iCTRL's Makefile does to a runner's Info.plists, for runners not
    built by `make ipa` (the simulator smoke test): register ictrl://,
    declare the Bonjour type, give the .xctest the runner's bundle id."""
    path = runner_app + "/Info.plist"
    data, fmt = load(path)
    add_url_scheme(data, "com.openminis.ictrl", "ictrl")
    append_unique(data, "NSBonjourServices", "_ictrl._tcp")
    save(path, data, fmt)
    runner_id = data["CFBundleIdentifier"]
    plugins = runner_app + "/PlugIns"
    for name in sorted(os.listdir(plugins)):
        if name.endswith(".xctest"):
            test_path = os.path.join(plugins, name, "Info.plist")
            test, test_fmt = load(test_path)
            test["CFBundleIdentifier"] = runner_id
            save(test_path, test, test_fmt)


def set_keys(path, assignments):
    data, fmt = load(path)
    for assignment in assignments:
        key, sep, value = assignment.partition("=")
        if not sep or not key:
            sys.exit(f"bad assignment {assignment!r}, expected KEY=VALUE")
        data[key] = value
    save(path, data, fmt)


def main(argv):
    if len(argv) >= 3 and argv[1] == "ictrl":
        ictrl(argv[2])
    elif len(argv) >= 3 and argv[1] == "sidestore":
        sidestore(argv[2])
    elif len(argv) >= 3 and argv[1] == "runner":
        runner(argv[2])
    elif len(argv) >= 4 and argv[1] == "set":
        set_keys(argv[2], argv[3:])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
