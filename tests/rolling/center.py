import gi,time
gi.require_version("Atspi","2.0")
from gi.repository import Atspi
Atspi.init()

def visit(node, depth=0):
    if depth>12:
        return
    name=node.get_name() or ""
    if name.startswith("Actualizaciones") and node.get_state_set().contains(Atspi.StateType.SHOWING):
        action=node.get_action_iface()
        if action:
            for i in range(action.get_n_actions()):
                kind=action.get_action_name(i).lower()
                if kind in ("press","click","activate"):
                    print(name,kind,flush=True)
                    if action.do_action(i):
                        raise SystemExit(0)
    for j in range(min(node.get_child_count(),150)):
        visit(node.get_child_at_index(j),depth+1)

for _ in range(12):
    desk=Atspi.get_desktop(0)
    for i in range(desk.get_child_count()):
        app=desk.get_child_at_index(i)
        print(app.get_name(),flush=True)
        if "control" in (app.get_name() or "").lower():
            visit(app)
    time.sleep(1)
raise SystemExit(1)
