#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Generate reviewable patches for the *isolated* distro publisher migration.

This does not change either checkout, create branches, run builds or publish.
The exact input commits are recorded, not silently rebased. Update and audit
the transforms if either target changes. Do not apply to a stable branch.
"""
from __future__ import annotations

import argparse
import difflib
import hashlib
import json
from pathlib import Path
import re
import subprocess

SOURCE_BASE = "a6930227824adbe62e987452a10f3b6b26b524f2"
ROLLING_BASE = "2354579280bd653cde65bdd6e6eae18ab05b1c88"
FORK = "https://github.com/julioayusoalende-hue/AyusOS-Software.git"


def once(text, old, new, label):
    if text.count(old) != 1:
        raise ValueError(f"{label}: expected exactly one matching marker")
    return text.replace(old, new, 1)


def regions(text, first, last, label):
    start = text.find(first)
    end = text.find(last, start + len(first))
    if start < 0 or end < 0 or text.count(first) != 1 or text.count(last) != 1:
        raise ValueError(f"{label}: cannot locate region")
    return text[:start]+text[end:]


def manifest(text, sha, compatibility):
    rows = text.splitlines(keepends=True)
    found = [i for i, row in enumerate(rows) if row.startswith("software|cachyos-packageinstaller|")]
    if len(found) != 1:
        raise ValueError("software entry not unique")
    rows[found[0]] = f"software|cachyos-packageinstaller|{compatibility}|{FORK}|{sha}\n"
    return "".join(row for row in rows if not row.startswith("update|cachy-update|"))


def resolve(text):
    return once(text, "    version=$(pacman -Spdd", f"""    # AyusOS Software owns source and version selection independently.
    if [[ $name == software ]]; then
        [[ $package == cachyos-packageinstaller && $source == {FORK} ]]
        [[ $revision =~ ^[a-f0-9]{{40}}$ && $baseline =~ ^([0-9]+:)?[0-9][a-zA-Z0-9._+]*-[0-9]+(\\.[0-9]+)?$ ]]
        printf '%s|%s|%s|%s|%s\\n' "$name" "$package" "$baseline" "$source" "$revision"
        continue
    fi
    version=$(pacman -Spdd""", "resolve")


def app_build(text):
    text=regions(text, '    if [[ $name == update ]]', '    if [[ $name == software', 'legacy updater')
    text=regions(text, 'python3 "$project/branding/apps/ayus-update/integrate.py"', 'cmake -S "$build_root/planificador"', 'legacy build')
    text = once(text, '    git -C "$build_root/$name" checkout --detach FETCH_HEAD\n', '''    git -C "$build_root/$name" checkout --detach FETCH_HEAD
    [[ $(git -C "$build_root/$name" rev-parse HEAD) == "$revision" ]]
    if [[ $name == software ]]; then
        [[ $repository == https://github.com/julioayusoalende-hue/AyusOS-Software.git ]]
        test -f "$build_root/software/packaging/version.tsv"
        return
    fi
''', "checkout pin")
    text = once(text, '''    if [[ $name == software && -f $build_root/$name/themes/classic.json ]]; then
        patch="$project/branding/apps/software-2.1.patch"
    fi
''', "", "old patch")
    text = once(text, 'git -C "$build_root/software" apply "$project/branding/apps/software-icono.patch"\n', "", "old icon patch")
    text = regions(text, 'icons="$project/archiso/airootfs/usr/local/share/icons/AyusOS/128x128/apps"\n',
                   'meson setup "$build_root/bienvenida/build"', "old image overlay")
    text = once(text, '''    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DBUILD_TESTING=OFF
cmake --build "$build_root/software/build" --parallel "$jobs"
''', '''    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX:PATH=/usr -DCMAKE_INSTALL_LIBDIR:PATH=lib -DBUILD_TESTING=ON
cmake --build "$build_root/software/build" --parallel "$jobs"
QT_QPA_PLATFORM=offscreen ctest --test-dir "$build_root/software/build" --output-on-failure --no-tests=error
bash "$build_root/software/packaging/stage.sh" "$build_root/software/build" "$build_root/software/stage"
''', "own CMake stage")
    return text


def app_labels(text):
    text = once(text, 'sed -i \'s/Arch and CachyOS mirrors/Arch and base system mirrors/g\' software/src/transaction.cpp\n', "", "software labels")
    # Keep kernel/bienvenida/planificador labels; no postprocessing of fork translations.
    return regions(text, "sed -i '\n    /<name>SourceBadge", "sed -i 's@<translation>Base repository", "translation block").split("sed -i 's@<translation>Base repository",1)[0]


def packages(text):
    text = once(text, "while IFS='|' read -r name package version source revision; do\n    found=false\n", '''software_stage="$builds/software/stage"
software_metadata="$builds/software/stage.runtime.tsv"
software_version="$builds/software/stage.version.tsv"
test -d "$software_stage/usr"
test -f "$software_metadata"
test -f "$software_version"
software_dep_re='^[a-zA-Z0-9@._+<>=:-]+$'
while IFS='|' read -r name package version source revision; do
    if [[ $name == software ]]; then
        [[ $package == cachyos-packageinstaller && $source == https://github.com/julioayusoalende-hue/AyusOS-Software.git ]]
        grep -Fxq "compatible-upstream|$version" "$software_version"
        [[ $(git -C "$builds/software" rev-parse HEAD) == "$revision" ]]
        while IFS='|' read -r kind dependency; do
            case "$kind" in
                '#'*) continue ;;
                depend) [[ $dependency =~ $software_dep_re ]]; printf '%s\\n' "$dependency" >> "$stage/apps.depends" ;;
                optdepend) [[ "$dependency" == *': '* && "$dependency" != *$'\\r'* ]]; printf '%s\\n' "$dependency" >> "$stage/apps.optdepends" ;;
                *) printf 'Metadato de software inválido: %s\\n' "$kind" >&2; exit 1 ;;
            esac
        done < "$software_metadata"
        printf '%s=%s\\n' "$package" "$version" >> "$stage/apps.provides"
        printf '%s\\n' "$package" >> "$stage/apps.replaces"
        continue
    fi
    found=false
''', "package assembly")
    text = once(text, '''install -m755 "$builds/software/build/cachyos-pi" "$apps/usr/bin/cachyos-pi"
install -m755 "$builds/software/build/cachyos-pi-scan" "$apps/usr/bin/cachyos-pi-scan"
install -m755 "$builds/software/build/cachyos-pi-helper" "$apps/usr/lib/cachyos-pi/cachyos-pi-helper"
''','''# Transfer only the fork's independently compiled files. A conflict with
# other app payloads is a release blocker, never an overwrite.
find "$software_stage" -mindepth 1 -print0 > "$stage/software-files"
while IFS= read -r -d '' entry; do
    relative=${entry#"$software_stage/"}
    [[ "$relative" == usr || "$relative" == usr/* ]]
    if [[ -d "$entry" && ! -L "$entry" ]]; then
        [[ ! -L "$apps/$relative" ]]
        if [[ -e "$apps/$relative" ]]; then [[ -d "$apps/$relative" ]]; fi
        continue
    fi
    [[ -f "$entry" || -L "$entry" ]]
    if [[ -e "$apps/$relative" || -L "$apps/$relative" ]]; then
        printf 'Colisión del staging de AyusOS Software: %s\\n' "$relative" >&2
        exit 1
    fi
done < "$stage/software-files"
cp -a -- "$software_stage/usr/." "$apps/usr/"
''', "own assets")
    text = once(text, "cachyos-pi|AyusOS Software|ayusos-software\n","", "already-branded desktop")
    return text


def native_packages(text):
    text = packages(text)
    text = regions(text,'install -m755 "$builds/update/src/tray/', 'install -Dm755 "$project/branding/packages/reconcile-mirrors.py"', 'old tray')
    text = regions(text,'install -d "$apps/usr/share/locale/es/LC_MESSAGES"', 'install -Dm644 "$project/branding/packages/ayusos-update-pending.svg" "$apps/usr/share/icons', 'old notification')
    return once(text,'install -Dm644 "$project/branding/packages/arch-update.timer" "$apps/usr/lib/systemd/user/arch-update.timer"',
                'bash "$builds/software/packaging/install-updater.sh" "$apps"', 'native tray')


def native_workflow(text):
    text = workflow(text)
    # Preserve the reboot hook assertions alongside native tray tests.
    return once(text, '          bash source/tests/check-update.sh\n          bash source/tests/check-tray.sh',
        """          bash source/tests/check-update.sh
          test -x /usr/lib/ayusos/software-check.py
          test ! -e /usr/share/arch-update/lib/check_updates.sh
          test "$(readlink -f /usr/lib/arch-update/arch-update-tray)" = /usr/bin/ayusos-software-tray
          grep -Fxq 'Exec=/usr/bin/cachyos-pi --updates' /usr/share/applications/arch-update.desktop
          grep -Fxq 'ExecStart=/usr/bin/python3 -I /usr/lib/ayusos/software-schedule automatic' /usr/lib/systemd/user/arch-update.service
          grep -Fxq 'Unit=ayusos-software-check.service' /usr/lib/systemd/user/arch-update.timer""", 'native checker tests')


def control_center(text):
    return once(text,
        '{"Actualizaciones","Abrir AyusOS Update en Ghostty","ayusos-update","Aplicaciones","/usr/bin/ghostty",{"-e",wrapper,"update"},"/usr/bin/arch-update"}',
        '{"Actualizaciones","Ver las actualizaciones en AyusOS Software","ayusos-update","Aplicaciones","/usr/bin/cachyos-pi",{"--updates"},"/usr/bin/cachyos-pi"}',
        "Control Center launcher")


def center_build(text, original):
    before=hashlib.sha256(original.encode()).hexdigest()
    after=hashlib.sha256(control_center(original).encode()).hexdigest()
    updated=once(text,before,after,"Control Center source checksum")
    return once(updated, "pkgrel=7\n","pkgrel=8\n","isolated test release")


def package_labels(text):
    # The fork is authoritative for its own desktop file, policy and metainfo.
    text = once(text, "}' usr/share/applications/*.desktop etc/xdg/autostart/arch-update-tray.desktop etc/skel/.config/autostart/cachyos-hello.desktop",
                "}' \"${other_desktops[@]}\" etc/xdg/autostart/arch-update-tray.desktop etc/skel/.config/autostart/cachyos-hello.desktop", "desktop filter")
    text = once(text, "# Preserve Exec, D-Bus identifiers, Polkit action IDs and authentication rules.\n",
                '''# Preserve Exec, D-Bus identifiers, Polkit action IDs and authentication rules.
other_desktops=()
for file in usr/share/applications/*.desktop; do
    [[ $file == usr/share/applications/cachyos-pi.desktop ]] || other_desktops+=("$file")
done
other_policies=()
for file in usr/share/polkit-1/actions/org.cachyos.*.policy; do
    [[ $file == usr/share/polkit-1/actions/org.cachyos.cachyos-pi.policy ]] || other_policies+=("$file")
done
''', "fork-owned metadata")
    text = once(text, '" usr/share/polkit-1/actions/org.cachyos.*.policy', '" "${other_policies[@]}"', "policy filter")
    text = regions(text, 'sed -Ei "s@(<name[^>]*>)[^<]*CachyOS', 'sed -i \'s/--app-name=CachyOS', "old software AppStream rewrite")
    return text


def workflow(text):
    old = "qt6-declarative qt6-tools appstream-qt"
    line = next((l for l in text.splitlines() if old in l and "pacman -Syu" in l), "")
    if not line:
        raise ValueError("missing build dependency installation")
    extra = " ".join(package for package in ("qt6-svg","pacman-contrib") if package not in line.split())
    new = "qt6-declarative qt6-tools flatpak appstream-qt" + (" " + extra if extra else "")
    text = once(text, old, new, "fork build dependency")
    text = once(text, "pacman -Q pacman glibc glib2 qt6-base qt6-declarative appstream-qt rust",
                "pacman -Q pacman glibc glib2 qt6-base qt6-declarative appstream-qt flatpak rust", "ABI inputs")
    text = once(text, """awk -F'|' '{ print "cachyos/" $2 }' "$manifest" """.rstrip(),
                """awk -F'|' '$1 != "software" { print "cachyos/" $2 }' "$manifest" """.rstrip(), "skip upstream binary")
    return text


def make_patches(source, rolling, sha, compatibility):
    if not re.fullmatch(r"[a-f0-9]{40}", sha) or not re.fullmatch(r"(?:[0-9]+:)?[0-9][a-zA-Z0-9._+]*-[0-9]+(?:\.[0-9]+)?", compatibility):
        raise ValueError("invalid pinned fork revision or provider compatibility")
    changes = {
        "tests/check-update.sh": lambda s: regions(regions(s,'helper="$root/usr/share/arch-update/lib/notification.sh"','tmpdir=$(mktemp -d)','old notification tests'), 'update_number=1 last_notif_id=', 'hook="$root/etc/pacman.d/hooks/', 'legacy alerts'),
        "branding/control-center/main.cpp": control_center,
        "branding/control-center/PKGBUILD": lambda s: center_build(s,(source/"branding/control-center/main.cpp").read_text()),
        "branding/apps/upstream.tsv": lambda s: manifest(s,sha,compatibility),
        "branding/apps/resolve-upstream.sh": resolve,
        "branding/apps/build.sh": app_build,
        "branding/apps/labels.sh": app_labels,
        "branding/packages/PKGBUILD": lambda s: once(once(s, "ayusos-control-center>=1.0.0-7", "ayusos-control-center>=1.0.0-8", "center version"), 'conflicts=("${replaces[@]}" arch-update)', 'conflicts=("${replaces[@]}" arch-update cachy-update)', "compatibility aliases"),
        "branding/packages/build.sh": native_packages,
        "branding/packages/labels.sh": package_labels,
        "branding/packages/workflow.yml": native_workflow,
    }
    def patch(root, mapping):
        result = []
        for path, transform in mapping.items():
            original = (root/path).read_text()
            new = transform(original)
            if original == new:
                raise ValueError(f"no diff: {path}")
            result.extend(difflib.unified_diff(original.splitlines(keepends=True),new.splitlines(keepends=True),
                fromfile="a/"+path,tofile="b/"+path))
        return "".join(result)
    return patch(source,changes),patch(rolling,{".github/workflows/pacman.yml":native_workflow})


def check_checkout(path, expected):
    def git(*args):
        return subprocess.check_output(["git","-C",str(path),*args],text=True).strip()
    if git("rev-parse","HEAD") != expected or git("status","--porcelain"):
        raise ValueError(f"checkout mismatch or dirty: {path}; expected {expected}")


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source",type=Path,required=True)
    parser.add_argument("--rolling",type=Path,required=True)
    parser.add_argument("--fork-sha",required=True)
    parser.add_argument("--compatibility",default="2.1.0-1")
    parser.add_argument("--out",type=Path,required=True)
    args=parser.parse_args()
    check_checkout(args.source,SOURCE_BASE)
    check_checkout(args.rolling,ROLLING_BASE)
    first,second=make_patches(args.source,args.rolling,args.fork_sha,args.compatibility)
    args.out.mkdir(exist_ok=False)
    (args.out/"ayusos-linux.patch").write_text(first)
    (args.out/"ayusos-rolling.patch").write_text(second)
    (args.out/"inputs.json").write_text(json.dumps({"source":SOURCE_BASE,"rolling":ROLLING_BASE,
        "fork":args.fork_sha,"provider_compatibility":args.compatibility},indent=2)+"\n")
    print("Patches generated, no repository modified. Review and test on isolated branches.")


if __name__=="__main__":
    main()
