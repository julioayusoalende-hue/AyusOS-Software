/* Minimal XEmbed system-tray host for a disposable Xvfb test. */
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <stdio.h>
#include <stdlib.h>

int main(void) {
    Display *d = XOpenDisplay(NULL);
    if (!d) return 1;
    int screen = DefaultScreen(d);
    Window root = RootWindow(d, screen);
    Window host = XCreateSimpleWindow(d, root, 5, 5, 32, 32, 0, 0, 0xffffff);
    Atom selection = XInternAtom(d, "_NET_SYSTEM_TRAY_S0", False);
    Atom opcode = XInternAtom(d, "_NET_SYSTEM_TRAY_OPCODE", False);
    Atom xembed = XInternAtom(d, "_XEMBED", False);
    XSelectInput(d, host, StructureNotifyMask | SubstructureNotifyMask);
    XMapRaised(d, host);
    XSetSelectionOwner(d, selection, host, CurrentTime);
    if (XGetSelectionOwner(d, selection) != host) return 2;
    XEvent announce = {0};
    announce.xclient.type = ClientMessage;
    announce.xclient.window = root;
    announce.xclient.message_type = XInternAtom(d, "MANAGER", False);
    announce.xclient.format = 32;
    announce.xclient.data.l[0] = CurrentTime;
    announce.xclient.data.l[1] = selection;
    announce.xclient.data.l[2] = host;
    XSendEvent(d, root, False, StructureNotifyMask, &announce);
    XFlush(d);
    printf("READY %lu\n", host); fflush(stdout);
    while (1) {
        XEvent event;
        XNextEvent(d, &event);
        if (event.type != ClientMessage || event.xclient.message_type != opcode ||
            event.xclient.data.l[1] != 0) continue;
        Window icon = (Window) event.xclient.data.l[2];
        XReparentWindow(d, icon, host, 0, 0);
        XMoveResizeWindow(d, icon, 0, 0, 32, 32);
        XEvent embedded = {0};
        embedded.xclient.type = ClientMessage;
        embedded.xclient.window = icon;
        embedded.xclient.message_type = xembed;
        embedded.xclient.format = 32;
        embedded.xclient.data.l[0] = CurrentTime;
        embedded.xclient.data.l[1] = 0; /* XEMBED_EMBEDDED_NOTIFY */
        embedded.xclient.data.l[3] = host;
        XSendEvent(d, icon, False, NoEventMask, &embedded);
        XMapRaised(d, icon);
        XFlush(d);
        printf("ICON %lu\n", icon); fflush(stdout);
    }
}
