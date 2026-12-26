"""Use Qt accessibility actions from inside the disposable Wayland desktop."""
import gi,os,sys,time
from pathlib import Path
gi.require_version("Atspi","2.0")
from gi.repository import Atspi
Atspi.init()

def visit(node, depth=0):
    if depth>25:
        return
    yield node
    for j in range(min(node.get_child_count(),200)):
        item=node.get_child_at_index(j)
        if item:
            yield from visit(item,depth+1)

def press(node):
    action=node.get_action_iface()
    if action:
        for i in range(action.get_n_actions()):
            kind=action.get_action_name(i).lower()
            if kind in ("press","click","activate"):
                return action.do_action(i)
    return False

mode=sys.argv[1]
seen=set()
for _ in range(45):
    desk=Atspi.get_desktop(0)
    for i in range(desk.get_child_count()):
        app=desk.get_child_at_index(i)
        name=app.get_name() or ""
        if name not in seen:
            print("Accessible application",name,flush=True)
            seen.add(name)
        pid=app.get_process_id()
        try:
            exe=Path(os.readlink(f"/proc/{pid}/exe")).name
        except OSError:
            continue
        if mode=="auth":
            if exe!="polkit-kde-authentication-agent-1":
                continue
            nodes=list(visit(app))
            fields=[n for n in nodes if n.get_role()==Atspi.Role.PASSWORD_TEXT]
            buttons=[n for n in nodes if n.get_name() in ("Authenticate","OK","Autenticar","Aceptar")]
            if len(fields)==1 and buttons:
                assert fields[0].get_editable_text_iface().set_text_contents(Path("/run/desktop/credential").read_text())
                time.sleep(.4)
                if any(press(n) for n in buttons):
                    print("POLKIT_SUBMITTED",pid)
                    sys.exit(0)
                sys.exit(1)
            continue
        if exe!={"center":"ayusos-control-center","update":"cachyos-pi","confirm":"ayusos-software-tray"}[mode]:
            continue
        for node in visit(app):
            label=node.get_name() or ""
            if label.replace("&","") not in {"center":["Actualizaciones"],"update":["Actualizar todo"],"confirm":["Yes","Sí"]}[mode]:
                continue
            if node.get_state_set().contains(Atspi.StateType.ENABLED) and press(node):
                print("ACTION",exe,label,flush=True)
                sys.exit(0)
    time.sleep(1)
raise SystemExit("No accessible action "+mode)
