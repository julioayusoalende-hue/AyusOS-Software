// SPDX-License-Identifier: GPL-3.0-or-later
#include <QApplication>
#include <QFile>
#include <QIcon>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLockFile>
#include <QMenu>
#include <QMessageBox>
#include <QInputDialog>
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
    QProcess operation, probe;
    const auto helper=u"/usr/lib/ayusos/software-restart"_s;
    auto* inspect=menu.addAction(u"Revisar servicios…"_s);
    auto* reboot=menu.addAction(u"Reiniciar el equipo…"_s);
    QString pending;
    bool engaged=false;
    auto enable=[&](bool ready) {
        inspect->setEnabled(ready);
        reboot->setEnabled(ready);
    };
    enable(false);
    auto available=[&] {
        return !engaged && checker.state()==QProcess::NotRunning && operation.state()==QProcess::NotRunning;
    };
    auto updateActions=[&] {
        enable(false);
        if (available() && probe.state()==QProcess::NotRunning)
            probe.start(helper,{u"probe"_s});
    };
    QObject::connect(&probe,&QProcess::finished,&app,[&](int code,QProcess::ExitStatus status) {
        enable(available() && status==QProcess::NormalExit && code==0);
    });
    QObject::connect(&menu,&QMenu::aboutToShow,&app,updateActions);
    QObject::connect(&checker,&QProcess::stateChanged,&app,updateActions);
    auto finish=[&] {
        engaged=false;
        pending.clear();
        updateActions();
    };
    auto fail=[&] {
        tray.showMessage(u"AyusOS Software"_s,u"Operación sin confirmar. Comprueba que no haya actualizaciones ni mantenimiento en curso."_s);
        finish();
    };
    auto begin=[&](const QString& action) {
        if (!available()) return;
        engaged=true;
        enable(false);
        pending=action;
        operation.start(helper,{u"probe"_s});
    };
    QObject::connect(inspect,&QAction::triggered,&app,[&] { begin(u"inspect"_s); });
    QObject::connect(reboot,&QAction::triggered,&app,[&] { begin(u"reboot"_s); });
    QObject::connect(&operation,&QProcess::errorOccurred,&app,[&](QProcess::ProcessError error) {
        if (error==QProcess::FailedToStart) fail();
    });
    QObject::connect(&operation,&QProcess::finished,&app,[&](int rc,QProcess::ExitStatus status) {
        const auto output=operation.readAllStandardOutput();
        const auto error=operation.readAllStandardError();
        if (status==QProcess::NormalExit && rc==126) return finish();
        if (status!=QProcess::NormalExit || rc || !error.trimmed().isEmpty() || output.size()>16384)
            return fail();
        const auto action=operation.arguments().first();
        if (action==u"inspect") {
            QStringList choices;
            for (auto line:QString::fromUtf8(output).split(u'\n',Qt::SkipEmptyParts)) {
                line=line.trimmed();
                if (line.startsWith(u'\'') && line.endsWith(u'\'')) line=line.mid(1,line.size()-2);
                if (line==u"cups.service" || line==u"colord.service" || line==u"avahi-daemon.service")
                    choices.append(line);
            }
            choices.removeDuplicates();
            if (choices.isEmpty()) {
                tray.showMessage(u"AyusOS Software"_s,u"No se encontraron servicios que se puedan reiniciar aquí."_s);
                return finish();
            }
            bool ok=false;
            pending=QInputDialog::getItem(nullptr,u"Reiniciar servicio"_s,
                u"Elige un servicio para reiniciarlo. Puede interrumpirse su uso."_s,choices,0,false,&ok);
            if (!ok) return finish();
        } else if (action==u"probe") {
            if (pending==u"reboot" && QMessageBox::question(nullptr,u"Reiniciar el equipo"_s,
                u"¿Reiniciar ahora? Guarda antes tu trabajo. Se cerrará la sesión."_s,
                QMessageBox::Yes|QMessageBox::No,QMessageBox::No)!=QMessageBox::Yes) return finish();
        } else return finish();
        if (checker.state()!=QProcess::NotRunning) return fail();
        operation.start(helper,{pending});
    });
    updateActions();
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
    QObject::connect(&timer,&QTimer::timeout,&app,[&] { if (menu.isVisible()) updateActions(); });
    timer.start(10000);
    render({});
    refresh();
    return app.exec();
}
