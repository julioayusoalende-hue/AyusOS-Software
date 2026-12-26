"""Use Qt accessibility actions from inside the disposable Wayland desktop."""
import gi,os,sys,time,subprocess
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
            if kind in ("press","click","activate","select"):
                return action.do_action(i)
    return False

mode=sys.argv[1]
seen=set()
for attempt in range(40):
    desk=Atspi.get_desktop(0)
    for i in range(desk.get_child_count()):
        app=desk.get_child_at_index(i)
        name=app.get_name() or ""
        if name not in seen:
            print("Accessible application",name,flush=True)
            seen.add(name)
        pid=app.get_process_id()
        if mode=="auth":
            if name!="polkit-kde-authentication-agent-1":
                continue
            unit=subprocess.check_output(["systemctl","--user","show","plasma-polkit-agent.service","-p","MainPID","--value"],text=True)
            if int(unit)!=pid:
                print("AUTH_PID_MISMATCH",unit.strip(),pid,flush=True)
                continue
            nodes=list(visit(app))
            fields=[n for n in nodes if n.get_role()==Atspi.Role.PASSWORD_TEXT]
            buttons=[n for n in nodes if (n.get_name() or "").replace("&","") in ("Authenticate","OK","Autenticar","Aceptar","Unlock","Authorize")]
            if attempt in (5,15,30):
                print("POLKIT",len(fields),[(n.get_role_name(), n.get_name()) for n in nodes if n.get_role()==Atspi.Role.PUSH_BUTTON],flush=True)
            if len(fields)==1 and fields[0].get_state_set().contains(Atspi.StateType.FOCUSED):
                print("POLKIT_FOCUSED",pid,flush=True)
                subprocess.run(["ydotool","type","--file","/run/desktop/credential"],check=True)
                time.sleep(.3)
                subprocess.run(["ydotool","key","28:1","28:0"],check=True)
                print("POLKIT_SUBMITTED",pid)
                sys.exit(0)
            continue
        try:
            exe=Path(os.readlink(f"/proc/{pid}/exe")).name
        except OSError:
            continue
        if exe!=('cachyos-pi' if mode in ('Actualizar todo','Settings','Frecuencia','Cada','Desactivada') else 'ayusos-control-center' if mode=='Actualizaciones' else 'ayusos-software-tray'):
            continue
        for node in visit(app):
            label=(node.get_name() or "").replace("&","")
            if attempt in (5,20) and label:
                print("NODE",label[:230],flush=True)
            # Qt can report a visible accessibility node as not SHOWING when
            # a scrollable sidebar clips it; explicit user-facing action remains
            # the real UI signal, not a backend invocation. Do not select hidden
            # ordinary controls.
            if not node.get_state_set().contains(Atspi.StateType.SHOWING) and not (mode=="Settings" and label in ("Settings","Ajustes","Configuración") and node.get_role()==Atspi.Role.PAGE_TAB):
                continue
            if mode=="wait" and sys.argv[2] in label:
                print("RESULT",label,flush=True)
                sys.exit(0)
            if (label.startswith(mode) or (mode=='Settings' and label in ['Ajustes','Configuración'])) and node.get_state_set().contains(Atspi.StateType.ENABLED) and press(node):
                print("ACTION",label,flush=True)
                sys.exit(0)
    time.sleep(1)
raise SystemExit("Missing control "+mode)
