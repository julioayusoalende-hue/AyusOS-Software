"""AT-SPI interaction with the real QML pages in the loopback test client."""
from pathlib import Path
import os,subprocess,time
import gi
gi.require_version("Atspi","2.0")
from gi.repository import Atspi
Atspi.init()
home=Path.home()
approved=set()
def walk(node,depth=0):
    if depth>26:
        return
    yield node
    for i in range(min(120,node.get_child_count())):
        child=node.get_child_at_index(i)
        if child:
            yield from walk(child,depth+1)

def validate():
    found=set()
    for pkg in (home/".cache/CachyOS/cachyos-pi/aur").rglob("PKGBUILD"):
        src=pkg.parent
        key=src.name
        assert key in {"lab-lib","lab-app"}
        def git(folder,*args):
            return subprocess.check_output(["git","-C",folder,*args]).decode().strip()
        ref=home/"recipes"/key
        head=git(ref,"rev-parse","HEAD")
        assert head==git(src,"rev-parse","HEAD")
        assert git(src,"status","--porcelain")==""
        for file in ["PKGBUILD",".SRCINFO"]:
            assert (src/file).read_bytes()==(ref/file).read_bytes()
        print("REVIEWED",key,head,flush=True)
        found.add(key)
    assert found and approved<=found
    return found

def click(prefix,expected=0):
    for i in range(30):
        desk=Atspi.get_desktop(0)
        for j in range(desk.get_child_count()):
            app=desk.get_child_at_index(j)
            if app.get_name()!="cachyos-pi":
                continue
            assert os.readlink(f"/proc/{app.get_process_id()}/exe")=="/opt/fixture/cachyos-pi"
            for node in walk(app):
                text=(node.get_name() or "").replace("&","")
                if i==12 and text and len(text)<190:
                    print("UI",text,flush=True)
                if not text.startswith(prefix) or not node.get_state_set().contains(Atspi.StateType.ENABLED):
                    continue
                if prefix in ("Install","AUR") and text!=prefix:
                    continue
                action=node.get_action_iface()
                print("TARGET",text,node.get_role_name(),[action.get_action_name(k) for k in range(action.get_n_actions())] if action else [],flush=True)
                if prefix=="AUR" and node.get_role()==Atspi.Role.PAGE_TAB:
                    obj=node.get_component_iface()
                    if obj:
                        obj.grab_focus()
                        time.sleep(.4)
                        if node.get_state_set().contains(Atspi.StateType.FOCUSED):
                            subprocess.run(["ydotool","key","57:1","57:0"],check=True)
                            print("QML_KEY",text,flush=True)
                            time.sleep(1)
                            return
                if action:
                    for index in range(action.get_n_actions()):
                        if action.get_action_name(index).lower() not in ("click","activate","press","toggle","select"):
                            continue
                        if expected:
                            checked=validate()
                            assert len(checked)==expected
                            approved.update(checked)
                        if action.do_action(index):
                            print("QML_ACTION",text,flush=True)
                            time.sleep(1)
                            return
        time.sleep(1)
    raise SystemExit("Missing QML action "+prefix)

click("AUR")
click("Review and update all")
click("I have read",1)
click("Next package",1)
click("I have read",2)
click("Build and update 2",2)
click("Install",2)
