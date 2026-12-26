// SPDX-License-Identifier: GPL-3.0-or-later
#include <QApplication>
#include <QFile>
#include <QIcon>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLockFile>
#include <QMenu>
#include <QMessageBox>
#include <QRegularExpression>
#include <QSet>
#include <QProcess>
#include <QStandardPaths>
#include <QSystemTrayIcon>
#include <QTimer>

using namespace Qt::StringLiterals;

int main(int argc,char** argv) {
    QApplication app(argc,argv);
    app.setQuitOnLastWindowClosed(false);
    QLockFile lock(QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation)+u"/ayusos-software-tray.lock"_s);
    if (!lock.tryLock()) return 0;
    QMenu menu;
    QSystemTrayIcon tray;
    QProcess reader, checker;
    auto open=[] { QProcess::startDetached(u"/usr/bin/cachyos-pi"_s,{u"--updates"_s}); };
    auto refresh=[&] {
        if (reader.state()==QProcess::NotRunning)
            reader.start(u"/usr/bin/python3"_s,{u"-I"_s,u"/usr/lib/ayusos/software-update-status.py"_s});
    };
    auto check=[&] {
        if (checker.state()==QProcess::NotRunning)
            checker.start(u"/usr/bin/python3"_s,{u"-I"_s,u"/usr/lib/ayusos/software-check.py"_s});
    };
    menu.addAction(u"Abrir AyusOS Software"_s,&app,open);
    menu.addAction(u"Comprobar"_s,&app,check);
    menu.addAction(u"Centro de Control"_s,&app,[] {
        QProcess::startDetached(u"/usr/bin/ayusos-control-center"_s,QStringList{});
    });
    QProcess services;
    auto* inspect=menu.addAction(u"Revisar servicios…"_s);
    QObject::connect(inspect,&QAction::triggered,&app,[&] {
        if (!QFile::exists(u"/usr/bin/checkservices"_s)) {
            tray.showMessage(u"AyusOS Software"_s,u"Se necesita archlinux-contrib para revisar servicios."_s);
            return;
        }
        inspect->setEnabled(false);
        services.start(u"/usr/bin/pkexec"_s,{u"/usr/bin/checkservices"_s,u"-F"_s,u"-P"_s,u"-R"_s,u"-L"_s,u"-S"_s});
    });
    QObject::connect(&services,&QProcess::errorOccurred,&app,[&] { inspect->setEnabled(true); });
    QObject::connect(&services,&QProcess::finished,&app,[&](int rc,QProcess::ExitStatus exit) {
        inspect->setEnabled(true);
        const auto output=services.readAllStandardOutput();
        const auto error=services.readAllStandardError();
        if (exit!=QProcess::NormalExit || rc!=0 || !error.trimmed().isEmpty() || output.size()>16384) {
            tray.showMessage(u"AyusOS Software"_s,u"No se pudo completar la revisión de servicios."_s);
            return;
        }
        const QRegularExpression pattern(u"^[a-zA-Z0-9][a-zA-Z0-9_.:@-]{0,200}\\.service$"_s);
        const QRegularExpression protectedUnit(u"^(display-manager|gdm|plasmalogin|sddm|lightdm|lxdm|slim|xdm|greetd|nodm|ly|lemurs|dbus|systemd.*|user@.*|NetworkManager|sshd)\\.service$"_s);
        QSet<QString> shown;
        for (auto line:QString::fromUtf8(output).split(u'\n',Qt::SkipEmptyParts)) {
            line=line.trimmed();
            if (line.startsWith(u"'"_s) && line.endsWith(u"'"_s)) line=line.mid(1,line.size()-2);
            if (!pattern.match(line).hasMatch() || protectedUnit.match(line).hasMatch() || shown.contains(line)) continue;
            shown.insert(line);
            if (QMessageBox::question(nullptr,u"Reiniciar servicio"_s,
                u"¿Reiniciar ahora %1? Puede interrumpir el servicio."_s.arg(line),
                QMessageBox::Yes|QMessageBox::No,QMessageBox::No)==QMessageBox::Yes) {
                auto* restart=new QProcess(&app);
                QObject::connect(restart,&QProcess::finished,&app,[&,restart](int code,QProcess::ExitStatus result) {
                    if (code!=0 || result!=QProcess::NormalExit)
                        tray.showMessage(u"AyusOS Software"_s,u"No se pudo confirmar el reinicio del servicio."_s);
                    restart->deleteLater();
                });
                restart->start(u"/usr/bin/systemctl"_s,{u"try-restart"_s,u"--"_s,line});
            }
        }
        if (shown.isEmpty()) tray.showMessage(u"AyusOS Software"_s,u"No se identificaron servicios que se puedan reiniciar aquí."_s);
    });
    menu.addAction(u"Reiniciar el equipo…"_s,&app,[] {
        // Open Plasma's confirmation dialog. Never issue a direct reboot.
        QProcess::startDetached(u"/usr/bin/busctl"_s,{u"--user"_s,u"call"_s,u"org.kde.LogoutPrompt"_s,
            u"/LogoutPrompt"_s,u"org.kde.LogoutPrompt"_s,u"promptReboot"_s});
    });
    menu.addAction(u"Salir"_s,&app,&QApplication::quit);
    tray.setContextMenu(&menu);
    QObject::connect(&tray,&QSystemTrayIcon::activated,&app,[&](auto reason) {
        if (reason==QSystemTrayIcon::Trigger) open();
    });
    QObject::connect(&tray,&QSystemTrayIcon::messageClicked,&app,open);
    QObject::connect(&checker,&QProcess::finished,&app,refresh);
    int previous=-1;
    auto render=[&](const QJsonObject& state) {
        const auto status=state.value(u"state"_s).toString();
        const bool busy=status==u"busy"_s || checker.state()!=QProcess::NotRunning;
        const int count=status==u"ready"_s && !busy ? state.value(u"count"_s).toInt(-1) : -1;
        QFile config(QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation)+u"/arch-update/arch-update.conf"_s);
        bool notify=true, hide=false;
        if (config.open(QIODevice::ReadOnly)) {
            for (const auto& line:config.read(65536).split('\n')) {
                if (line.trimmed()=="NoNotification") notify=false;
                if (line.trimmed()=="ShowTrayWhenRelevant") hide=true;
            }
        }
        const auto title=busy ? u"Comprobación o actualización en curso"_s
            : count<0 ? u"Actualizaciones sin confirmar"_s
            : count==0 ? u"Sistema al día"_s : u"Actualizaciones disponibles: %1"_s.arg(count);
        tray.setToolTip(title);
        tray.setIcon(QIcon::fromTheme(count<0 ? u"dialog-warning"_s : count>0 ? u"system-software-update"_s : u"emblem-default"_s,
            QIcon(u"/usr/share/icons/hicolor/scalable/apps/ayusos-software.svg"_s)));
        tray.setVisible(!hide || count!=0);
        if (notify && count>0 && previous!=count)
            tray.showMessage(u"AyusOS Software"_s,title);
        if (count>=0) previous=count;
    };
    QObject::connect(&reader,&QProcess::finished,&app,[&](int rc,QProcess::ExitStatus status) {
        const auto result=QJsonDocument::fromJson(reader.readAllStandardOutput()).object();
        render(rc==0 && status==QProcess::NormalExit && result.value(u"protocol"_s).toInt()==1 ? result : QJsonObject{});
    });
    QObject::connect(&reader,&QProcess::errorOccurred,&app,[&] { render({}); });
    QTimer timer;
    QObject::connect(&timer,&QTimer::timeout,&app,refresh);
    timer.start(10000);
    render({});
    refresh();
    return app.exec();
}
