#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

here=Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location("prepare",here/"prepare-distro-integration.py")
module=importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class MigrationTest(unittest.TestCase):
    def test_only_software_source_is_pinned(self):
        old="other|pkg|1-1|url|sha\nsoftware|cachyos-packageinstaller|2-1|old|oldsha\n"
        new=module.manifest(old,"a"*40,"2.1.0-1")
        self.assertIn("other|pkg|1-1|url|sha\n",new)
        self.assertIn("software|cachyos-packageinstaller|2.1.0-1|"+module.FORK+"|"+"a"*40,new)
        with self.assertRaises(ValueError):
            module.manifest(old+old,"a"*40,"2.1.0-1")

    def test_publisher_does_not_download_upstream_software(self):
        old='''          pacman -Syu --noconfirm --needed qt6-declarative qt6-tools appstream-qt
          pacman -Q pacman glibc glib2 qt6-base qt6-declarative appstream-qt rust
          mapfile -t upstream_packages < <(awk -F'|' '{ print "cachyos/" $2 }' "$manifest")
          mapfile -t legacy < <(awk -F'|' '{ print "cachyos/" $2 }' upstream.tsv)
'''
        new=module.workflow(old)
        self.assertIn("'$1 != \"software\" { print \"cachyos/\" $2 }'",new)
        self.assertIn("qt6-svg",new)
        self.assertIn("pacman-contrib",new)
        self.assertIn("appstream-qt flatpak rust",new)
        self.assertIn('mapfile -t legacy < <(awk -F\'|\' \'{ print "cachyos/" $2 }\' upstream.tsv)',new)

    def test_resolver_skips_binary_lookup(self):
        script='''#!/usr/bin/env bash
set -euo pipefail
while IFS='|' read -r name package baseline source revision; do
    version=$(pacman -Spdd)
    printf '%s|%s|%s|%s|%s\\n' "$name" "$package" "$version" "$source" "$revision"
done < "$1"
'''
        script=module.resolve(script)
        with tempfile.TemporaryDirectory() as root:
            directory=Path(root)
            resolver=directory/"resolver.sh"
            resolver.write_text(script)
            pacman=directory/"pacman"
            pacman.write_text("#!/bin/sh\nexit 99\n")
            pacman.chmod(0o755)
            manifest=directory/"input.tsv"
            line="software|cachyos-packageinstaller|2.1.0-1|"+module.FORK+"|"+"a"*40
            manifest.write_text(line+"\n")
            env={**os.environ,"PATH":str(directory)+":"+os.environ["PATH"]}
            result=subprocess.run(["bash",str(resolver),str(manifest)],env=env,text=True,capture_output=True,check=True)
            self.assertEqual(result.stdout.strip(),line)

    def test_cold_flatpak_remote(self):
        row='flatpak remote-ls --updates --cached --columns=name || return'
        self.assertEqual(module.tray_query((row+'\n')*2), (row.replace(' --cached','')+'\n')*2)
        with self.assertRaises(ValueError):
            module.tray_query(row)

    def test_dependency_pins_are_complete(self):
        build=(here.parent/"CMakeLists.txt").read_text()+(here.parent/"libpi/tests/CMakeLists.txt").read_text()
        for row in (here/"source-pins.tsv").read_text().splitlines():
            if row.startswith("#"):
                continue
            repo, version, sha = row.split("|")
            self.assertRegex(sha,r"^[a-f0-9]{40}$")
            self.assertIn("GITHUB_REPOSITORY "+repo,build)
            self.assertIn("GIT_TAG "+sha,build)

    def test_staged_file_collisions_do_not_overwrite(self):
        minimal='''while IFS='|' read -r name package version source revision; do
    found=false
done
install -m755 "$builds/software/build/cachyos-pi" "$apps/usr/bin/cachyos-pi"
install -m755 "$builds/software/build/cachyos-pi-scan" "$apps/usr/bin/cachyos-pi-scan"
install -m755 "$builds/software/build/cachyos-pi-helper" "$apps/usr/lib/cachyos-pi/cachyos-pi-helper"
cachyos-pi|AyusOS Software|ayusos-software
bash "$project/branding/packages/labels.sh" "$apps"
'''
        updated=module.packages(minimal)
        start=updated.index('find "$software_stage" -mindepth')
        end=updated.index('cp -a -- "$software_stage/usr/." "$apps/usr/"',start)+len('cp -a -- "$software_stage/usr/." "$apps/usr/"')
        with tempfile.TemporaryDirectory() as root:
            base=Path(root); stage=base/"stage"; apps=base/"apps"; control=base/"control"
            (stage/"usr/bin").mkdir(parents=True);(apps/"usr/bin").mkdir(parents=True);control.mkdir()
            (stage/"usr/bin/cachyos-pi").write_text("new")
            command=["bash","-e","-c",updated[start:end]]
            env={**os.environ,"software_stage":str(stage),"apps":str(apps),"stage":str(control)}
            desktop=apps/"usr/share/applications/arch-update.desktop"
            desktop.parent.mkdir(parents=True)
            desktop.write_text("[Desktop Entry]\nTerminal=true\nExec=arch-update\n[Desktop Action Check]\nExec=arch-update --check\n")
            subprocess.run(["bash","-e","-c",updated[updated.index("tray_entry="):]],env=env,check=True)
            self.assertIn("Terminal=false\nExec=/usr/bin/cachyos-pi --updates", desktop.read_text())
            self.assertIn("Exec=arch-update --check",desktop.read_text())
            subprocess.run(command,env=env,check=True)
            self.assertEqual((apps/"usr/bin/cachyos-pi").read_text(),"new")
            (apps/"usr/bin/cachyos-pi").write_text("original")
            result=subprocess.run(command,env=env,capture_output=True)
            self.assertNotEqual(result.returncode,0)
            self.assertEqual((apps/"usr/bin/cachyos-pi").read_text(),"original")


if __name__=="__main__":
    unittest.main()
