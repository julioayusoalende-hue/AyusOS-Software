#!/bin/bash
set -Eeuo pipefail
cd /run/desktop
exec >output 2>&1
trap 'touch done' EXIT
trap 'echo "AUR_UI_ERROR $LINENO"; tail -40 client.log || :' ERR
export YDOTOOL_SOCKET=/run/lab-input
test "$XDG_SESSION_TYPE" = wayland
pgrep -x kwin_wayland
pgrep -x plasmashell
# Supply the isolated RPC's two offers using the normal status writer.
# Do not run the public AUR checker against lab package names.
python3 -I - <<'CHECK'
from pathlib import Path
import runpy,json,urllib.request,subprocess
home=Path.home()
offers=json.load(urllib.request.urlopen("http://127.0.0.1:18888/rpc/v5/info?arg%5B%5D=lab-app&arg%5B%5D=lab-lib"))["results"]
assert {o["Name"] for o in offers}=={"lab-lib","lab-app"}
rows=[subprocess.check_output(["pacman","-Q",o["Name"]],text=True).strip()+" -> "+o["Version"] for o in offers]
print("LOCAL_RPC_STATUS",rows)
runpy.run_path("/usr/lib/ayusos/software-check.py")["publish"](home/".local/state/arch-update",home/".config/arch-update/arch-update.conf",lambda _:dict(packages=[],aur=rows,flatpak=[]))
CHECK
LANGUAGE=es_ES LANG=es_ES.UTF-8 LC_ALL=es_ES.UTF-8 QT_QPA_PLATFORM=wayland /opt/fixture/cachyos-pi --updates >client.log 2>&1 &
sleep 6
timeout 170 python3 aur-ui.py
test -e /home/tester/recipes/lab-app/PKGBUILD
timeout 55 python3 center.py auth
for i in {1..80}; do
    if [[ $(cat /opt/recipes/lab-app) == 2 ]]; then break; fi
    sleep 1
done
for name in lab-lib lab-app; do
    test "$(cat /opt/recipes/$name)" = 2
    test "$(pacman -Q "$name")" = "$name 2-1"
done
pacman -T lab-lib=2-1
echo AUR_QML_PASS
