#!/usr/bin/env python3
"""Verify the package graph and the most common ways sources cross its boundaries."""

import json
import re
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PRODUCTION = {
    "FileSafety": set(),
    "RuleCore": {"FileSafety"},
    "RuleApplication": {"RuleCore"},
    "MacFileSystem": {"RuleCore", "RuleApplication", "FileSafety"},
    "LocalStore": {"RuleCore", "RuleApplication", "AppUpdates"},
    "SharedUI": set(),
    "FolderFeatures": {"SharedUI", "RuleCore"},
    "HomebrewUpdate": set(),
    "AppUpdates": set(),
    "InstalledApps": {"HomebrewUpdate", "FileSafety"},
    "MacAppUpdates": {"AppUpdates", "HomebrewUpdate", "InstalledApps"},
    "AppUpdatesFeature": {"AppUpdates", "SharedUI"},
    "AppCleanerFeature": {"InstalledApps", "SharedUI"},
    "Upkima": {
        "RuleCore", "RuleApplication", "MacFileSystem", "LocalStore", "SharedUI",
        "FolderFeatures", "HomebrewUpdate", "AppUpdates", "InstalledApps", "MacAppUpdates", "AppUpdatesFeature", "FileSafety", "AppCleanerFeature",
    },
    "UpkimaExecutable": {"Upkima"},
    "UpkimaUpdater": {"HomebrewUpdate"},
    "UpkimaCLI": {"RuleCore", "RuleApplication", "MacFileSystem", "LocalStore"},
}
TESTS = {
    "PolicyTests": {"RuleCore", "MacFileSystem"},
    "HomebrewUpdateTests": {"HomebrewUpdate"},
    "RuleCoreTests": {"RuleCore"},
    "MacFileSystemTests": {"MacFileSystem", "RuleCore"},
    "RuleApplicationTests": {"RuleApplication", "RuleCore", "MacFileSystem", "LocalStore"},
    "InstalledAppsTests": {"InstalledApps"},
    "AppCleanerFeatureTests": {"AppCleanerFeature", "InstalledApps"},
    "AppUpdatesTests": {"AppUpdates", "MacAppUpdates", "AppUpdatesFeature", "InstalledApps"},
    "LocalStoreTests": {"LocalStore", "RuleCore", "RuleApplication", "AppUpdates"},
    "UpkimaTests": {
        "Upkima", "RuleCore", "AppUpdatesFeature", "RuleApplication",
        "FolderFeatures", "MacFileSystem", "LocalStore",
    },
}
EXECUTABLES = {"UpkimaExecutable", "UpkimaUpdater", "UpkimaCLI"}

# These targets implement policy or present state. Platform I/O lives in adapters or the app shell.
SDK_IMPORTS = {
    "RuleCore": {"CryptoKit", "Foundation"},
    "RuleApplication": {"Foundation", "Observation"},
    "AppUpdates": {"Foundation", "Observation"},
    "SharedUI": {"AppKit", "Foundation", "SwiftUI"},
    "FolderFeatures": {"AppKit", "Foundation", "Observation", "SwiftUI", "UniformTypeIdentifiers"},
    "AppUpdatesFeature": {"AppKit", "Foundation", "Observation", "SwiftUI"},
    "AppCleanerFeature": {"AppKit", "Foundation", "Observation", "SwiftUI", "UniformTypeIdentifiers"},
}
IMPORT = re.compile(
    r"^[ \t]*(?:(?:@\w+(?:\([^\n]*?\))?|public|package|internal|fileprivate|private)[ \t]+)*"
    r"import[ \t]+(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?(\w+)",
    re.MULTILINE,
)
NON_CODE = re.compile(
    r'//[^\n]*|/\*[\s\S]*?\*/|(?P<raw>#+)(?P<quote>"""|")[\s\S]*?(?P=quote)(?P=raw)'
    r'|"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"'
)
SIDE_EFFECT = re.compile(
    r"\b(?:FileManager|FileHandle|URLSession|Process|NSApplication|NSWorkspace|NSRunningApplication|NSFileCoordinator|"
    r"NSOpenPanel|NSSavePanel|SMAppService|UNUserNotificationCenter|UserDefaults)\s*(?=[.(])"
    r"|\b(?:NSApp)\b"
    r"|\b(?:Data|NSData|String|NSString)\s*\(\s*contentsOf(?:File|URL)?\s*:"
    r"|\.\s*write\s*\(\s*to(?:File)?\s*:"
    r"|\b(?:openat|fstatat|getattrlistat|renameatx_np|unlinkat|mkdirat|fopen|posix_spawn|"
    r"FSEventStream\w+|SecItem\w+|sqlite3_\w+)\s*(?=\()"
)


def read_manifest():
    result = subprocess.run(
        ["swift", "package", "--manifest-cache", "local", "dump-package"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    )
    return json.loads(result.stdout)


def check_manifest(manifest, errors):
    expected = PRODUCTION | TESTS
    targets = {target["name"]: target for target in manifest["targets"]}
    for name in sorted(expected.keys() - targets.keys()):
        errors.append(f"Package.swift: target {name} is missing")
    for name in sorted(targets.keys() - expected.keys()):
        errors.append(f"Package.swift: unexpected target {name}")
    for name in sorted(expected.keys() & targets.keys()):
        target = targets[name]
        kind = "test" if name in TESTS else "executable" if name in EXECUTABLES else "regular"
        if target["type"] != kind:
            errors.append(f"Package.swift: {name} must be a {kind} target")
        dependencies = []
        for dependency in target["dependencies"]:
            edge = dependency.get("byName") or dependency.get("target")
            if not edge or any(value is not None for value in edge[1:]):
                errors.append(f"Package.swift: {name} has an unsupported dependency {dependency}")
                continue
            dependencies.append(edge[0])
        if sorted(dependencies) != sorted(expected[name]):
            errors.append(
                f"Package.swift: {name} dependencies are {sorted(dependencies)}, expected {sorted(expected[name])}"
            )
        source_root = "Tests" if name in TESTS else "Sources"
        if target.get("path") not in (None, f"{source_root}/{name}"):
            errors.append(f"Package.swift: {name} must use {source_root}/{name}")
    if manifest["dependencies"]:
        errors.append("Package.swift: unexpected external package dependencies")
    if manifest["swiftLanguageVersions"] != ["6"]:
        errors.append("Package.swift: expected Swift 6 language mode")
    if manifest["toolsVersion"]["_version"] != "6.0.0":
        errors.append("Package.swift: expected Swift tools version 6.0")
    if [(p["platformName"], p["version"]) for p in manifest["platforms"]] != [("macos", "14.0")]:
        errors.append("Package.swift: expected the macOS 14 deployment target")
    products = {product["name"]: (product["type"], product["targets"]) for product in manifest["products"]}
    expected_products = {
        "Upkima": ({"executable": None}, ["UpkimaExecutable"]),
        "UpkimaUpdater": ({"executable": None}, ["UpkimaUpdater"]),
        "upkima-cli": ({"executable": None}, ["UpkimaCLI"]),
        "UpkimaApp": ({"library": ["automatic"]}, ["Upkima"]),
    }
    if products != expected_products:
        errors.append("Package.swift: unexpected app library or executable products")


def check_sources(source_root, targets, errors):
    for directory in sorted((ROOT / source_root).iterdir()):
        if directory.is_dir() and directory.name not in targets and any(directory.rglob("*.swift")):
            errors.append(f"{directory.relative_to(ROOT)}: Swift sources are outside the manifest graph")
    for name, dependencies in sorted(targets.items()):
        directory = ROOT / source_root / name
        sources = sorted(directory.rglob("*.swift"))
        if not sources:
            errors.append(f"{directory.relative_to(ROOT)}: no Swift sources found")
        imported = set()
        for path in sources:
            code = NON_CODE.sub(
                lambda match: re.sub(r"[^\n]", " ", match.group()),
                path.read_text(encoding="utf-8"),
            )
            path_label = path.relative_to(ROOT)
            for match in IMPORT.finditer(code):
                module = match.group(1)
                imported.add(module)
                line = code.count("\n", 0, match.start(1)) + 1
                if module in PRODUCTION or module in TESTS:
                    if module not in dependencies:
                        errors.append(f"{path_label}:{line}: {name} may not import {module}")
                elif name in SDK_IMPORTS and module not in SDK_IMPORTS[name]:
                    errors.append(f"{path_label}:{line}: {name} may not import {module}")
            if name in SDK_IMPORTS:
                for match in SIDE_EFFECT.finditer(code):
                    line = code.count("\n", 0, match.start()) + 1
                    errors.append(
                        f"{path_label}:{line}: move the {match.group().strip()} call into a platform adapter"
                    )
        for unused in sorted(dependencies - imported):
            errors.append(f"Package.swift: {name} declares {unused} but never imports it")


def main():
    errors = []
    try:
        check_manifest(read_manifest(), errors)
        check_sources("Sources", PRODUCTION, errors)
        check_sources("Tests", TESTS, errors)
    except subprocess.CalledProcessError as error:
        print(error.stderr.strip() or str(error), file=sys.stderr)
        return 1
    except (OSError, ValueError, KeyError) as error:
        print(f"Architecture check could not read the project: {error}", file=sys.stderr)
        return 1
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"Architecture checks passed for {len(PRODUCTION)} production and {len(TESTS)} test targets.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
