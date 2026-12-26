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

    def test_native_tray(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            tray=root/"usr/bin/ayusos-software-tray"
            tray.parent.mkdir(parents=True)
            tray.touch(mode=0o755)
            subprocess.run(["bash",str(here/"install-updater.sh"),tmp],check=True)
            self.assertEqual((root/"usr/lib/arch-update/arch-update-tray").resolve(),tray)
            self.assertIn("software-schedule automatic",(root/"usr/lib/systemd/user/arch-update.service").read_text())
            self.assertEqual((root/"usr/lib/systemd/user/ayusos-software-check.timer").readlink().as_posix(),"arch-update.timer")
            self.assertEqual((root/"usr/lib/systemd/user/graphical-session.target.wants/ayusos-software-resume.service").readlink().as_posix(),"../ayusos-software-resume.service")
            self.assertIn("Exec=/usr/bin/cachyos-pi --updates",(root/"usr/share/applications/arch-update.desktop").read_text())

    def test_aur_spanish(self):
        import re
        import xml.etree.ElementTree as ET
        tree=ET.parse(here.parent/"i18n/cachyos-pi_es.ts")
        for name in ("AurPage","AurDetailsPage"):
            catalog={m.findtext("source"):m.find("translation") for c in tree.iter("context") if c.findtext("name")==name for m in c.findall("message")}
            for source in re.findall(r'qsTr\("([^"]+)"',(here.parent/"qml"/(name+".qml")).read_text()):
                translation=catalog[source]
                self.assertIsNone(translation.get("type"),source)
                for item in translation.findall("numerusform") or [translation]:
                    self.assertTrue(item.text.strip(),source)
                    self.assertEqual(sorted(re.findall(r"%[n0-9]+",source)),sorted(re.findall(r"%[n0-9]+",item.text)))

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
            subprocess.run(command,env=env,check=True)
            self.assertEqual((apps/"usr/bin/cachyos-pi").read_text(),"new")
            (apps/"usr/bin/cachyos-pi").write_text("original")
            result=subprocess.run(command,env=env,capture_output=True)
            self.assertNotEqual(result.returncode,0)
            self.assertEqual((apps/"usr/bin/cachyos-pi").read_text(),"original")


if __name__=="__main__":
    unittest.main()
