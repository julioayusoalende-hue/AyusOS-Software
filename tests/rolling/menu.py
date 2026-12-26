"""Trigger the real tray's D-Bus menu in this isolated login only."""
import os,sys,time
from gi.repository import Gio, GLib
bus=Gio.bus_get_sync(Gio.BusType.SESSION,None)
def call(service,path,interface,method,signature,args):
    return bus.call_sync(service,path,interface,method,GLib.Variant(signature,args),None,
                         Gio.DBusCallFlags.NONE,3000,None).unpack()[0]
def prop(service,path,interface,name):
    return call(service,path,"org.freedesktop.DBus.Properties","Get","(ss)",(interface,name))
items=prop("org.kde.StatusNotifierWatcher","/StatusNotifierWatcher","org.kde.StatusNotifierWatcher","RegisteredStatusNotifierItems")
for item in items:
    dest,path=item.split("/",1)
    pid=call("org.freedesktop.DBus","/org/freedesktop/DBus","org.freedesktop.DBus","GetConnectionUnixProcessID","(s)",(dest,))
    try:
        if os.readlink(f"/proc/{pid}/exe")!="/usr/bin/ayusos-software-tray":
            continue
    except OSError:
        continue
    path=prop(dest,"/"+path,"org.kde.StatusNotifierItem","Menu")
    def menu(method,sig,args):
        resp=bus.call_sync(dest,path,"com.canonical.dbusmenu",method,GLib.Variant(sig,args),
                           None,Gio.DBusCallFlags.NONE,5000,None)
        return resp.unpack()
    menu("AboutToShow","(i)",(0,))
    time.sleep(2)
    _,root=menu("GetLayout","(iias)",(0,1,[]))
    for index,props,_ in root[2]:
        if "Reiniciar el equipo" not in props.get("label","").replace("&",""):
            continue
        if sys.argv[1]=="blocked":
            assert not props.get("enabled",True)
            print("REBOOT_MENU_BLOCKED")
        else:
            assert sys.argv[1]=="request" and props.get("enabled",True)
            menu("Event","(isvu)",(index,"clicked",GLib.Variant("i",0),0))
            print("REBOOT_MENU_REQUEST")
        sys.exit(0)
raise SystemExit("No tray action")
