// SPDX-License-Identifier: GPL-3.0-or-later
#include <QDialog>
#include <QElapsedTimer>
#include <QThread>
#include <QDialogButtonBox>
#include <QLabel>
#include <QPushButton>
#include <QVBoxLayout>
#include <QComboBox>
#include <QApplication>
#include <QFile>
#include <QDir>
#include <unistd.h>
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

static int review(bool automatic) {
    const auto helper=u"/usr/lib/ayusos/software-restart"_s;
    auto warning=[] {
        QMessageBox::warning(nullptr,u"AyusOS Software"_s,
            u"No se pudo confirmar la operación. Revisa el estado desde la bandeja cuando termine cualquier actualización o mantenimiento."_s);
        return 1;
    };
    auto busy=[] {
        QMessageBox::information(nullptr,u"AyusOS Software · Reinicios pendientes"_s,
            u"Hay una comprobación, actualización o mantenimiento en curso. Puedes consultar los reinicios pendientes cuando termine, desde la bandeja."_s);
        return 17;
    };
    // A verified update immediately starts another shared status check. Its
    // consulta.lock can legitimately prevent the independent, guarded restart
    // review. Retry ONLY the read-only pending query, never any restart/action.
    QElapsedTimer elapsed;
    elapsed.start();
    constexpr qint64 maxWait=300000;
    unsigned long pause=1000;
    QStringList actions;
    for (;;) {
        QProcess probe;
        probe.start(helper,{u"pending"_s});
        if (!probe.waitForFinished(15000) || probe.exitStatus()!=QProcess::NormalExit) return warning();
        if (probe.exitCode()==17) {
            if (!automatic) return busy();
            // The recommendations are persisted; a long-running operation
            // leaves them available from the tray, without a false failure.
            const auto remaining=maxWait-elapsed.elapsed();
            if (remaining<=0) return 17;
            QThread::msleep(qMin(pause,static_cast<unsigned long>(remaining)));
            pause=qMin(pause*2,10000UL);
            continue;
        }
        if (probe.exitCode()!=0) return warning();
        actions=QString::fromUtf8(probe.readAllStandardOutput()).split(u'\n',Qt::SkipEmptyParts);
        break;
    }
    if (actions.isEmpty() && !automatic)
        QMessageBox::information(nullptr,u"AyusOS Software"_s,u"No hay avisos guardados vigentes. Puedes revisar otros servicios desde la bandeja."_s);
    if (actions.isEmpty()) return 0;
    QDialog box;
    box.setWindowTitle(u"AyusOS Software · Reinicios pendientes"_s);
    auto* layout=new QVBoxLayout(&box);
    auto label=[&](const QString& text) {
        auto* item=new QLabel(text,&box);
        item->setTextFormat(Qt::PlainText);
        item->setWordWrap(true);
        layout->addWidget(item);
    };
    const bool migration=actions.contains(u"migration"_s);
    const bool reboot=migration || actions.contains(u"recommended"_s);
    if (migration) label(u"AyusOS Software sustituye a Update. Se recomienda reiniciar para evitar interferencias con la bandeja anterior. Guarda tu trabajo antes de cerrar la sesión."_s);
    else if (reboot) label(u"Se recomienda reiniciar el equipo. Guarda tu trabajo antes de cerrar la sesión. El reinicio completo incluye los servicios."_s);
    auto* choices=new QComboBox(&box);
    QStringList manual;
    for (const auto& action:actions) {
        if (action.startsWith(u"manual:")) manual.append(action.mid(7));
        else if (action.startsWith(u"cups.service:") || action.startsWith(u"colord.service:") || action.startsWith(u"avahi-daemon.service:"))
            choices->addItem(action.section(u':',0,0), action);
        else if (action!=u"recommended" && action!=u"migration") return warning();
    }
    if (!manual.isEmpty()) label(u"Servicios actualizados que requieren revisión manual por seguridad: %1"_s.arg(manual.join(u", "_s)));
    if (choices->count()) {
        label(u"Puedes reiniciar solo un servicio cuyo ejecutable cambió. Su uso se interrumpirá. Espera a que terminen los trabajos activos."_s);
        layout->addWidget(choices);
    } else choices->hide();
    label(u"Puedes volver desde la bandeja en «Reinicios pendientes»."_s);
    auto* buttons=new QDialogButtonBox(&box);
    layout->addWidget(buttons);
    QString selected;
    auto* later=buttons->addButton(u"Más tarde"_s,QDialogButtonBox::RejectRole);
    QObject::connect(later,&QPushButton::clicked,&box,&QDialog::reject);
    if (reboot) {
        auto* now=buttons->addButton(u"Reiniciar ahora"_s,QDialogButtonBox::ActionRole);
        now->setAutoDefault(false);
        QObject::connect(now,&QPushButton::clicked,&box,[&] {selected=migration ? u"migration-reboot"_s : u"recommended"_s; box.accept();});
    }
    if (choices->count()) {
        auto* service=buttons->addButton(u"Reiniciar servicio"_s,QDialogButtonBox::ActionRole);
        service->setAutoDefault(false);
        QObject::connect(service,&QPushButton::clicked,&box,[&] {selected=choices->currentData().toString(); box.accept();});
    }
    later->setDefault(true);
    later->setFocus();
    box.resize(520,box.sizeHint().height());
    if (box.exec()!=QDialog::Accepted || selected.isEmpty()) return 0;
    const int rc=QProcess::execute(helper,{selected});
    if (rc==17) return busy(); // No retry after explicit confirmation.
    if (rc && rc!=126) return warning();
    return 0;
}

int main(int argc,char** argv) {
    QApplication app(argc,argv);
    app.setQuitOnLastWindowClosed(false);
    if (app.arguments().contains(u"--after-update"_s) || app.arguments().contains(u"--review"_s)) {
        QLockFile reviewLock(QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation)+u"/ayusos-restart-review.lock"_s);
        if (!reviewLock.tryLock()) return 1;
        return review(app.arguments().contains(u"--after-update"_s));
    }
    if (QFile::exists(u"/run/ayusos-software-migrated"_s)) {
        QProcess::startDetached(u"/usr/lib/ayusos/software-restart"_s,{u"migration"_s});
        QDir proc(u"/proc"_s);
        for (const auto& pid:proc.entryList(QDir::Dirs|QDir::NoDotAndDotDot)) {
            QFileInfo exe(u"/proc/%1/exe"_s.arg(pid));
            if (exe.ownerId()==::getuid() && exe.symLinkTarget().startsWith(u"/usr/lib/arch-update/arch-update-tray"_s)) return 0;
        }
    }
    QLockFile lock(QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation)+u"/ayusos-software-tray.lock"_s);
    if (!lock.tryLock()) return 0;
    QMenu menu;
    QSystemTrayIcon tray;
    QProcess reader, checker;
    auto open=[] { QProcess::startDetached(u"/usr/bin/cachyos-pi"_s,{u"--updates-from-tray"_s}); };
    auto refresh=[&] {
        if (reader.state()==QProcess::NotRunning)
            reader.start(u"/usr/bin/python3"_s,{u"-I"_s,u"/usr/lib/ayusos/software-update-status.py"_s});
    };
    auto check=[&] {
        if (checker.state()==QProcess::NotRunning)
            checker.start(u"/usr/bin/python3"_s,{u"-I"_s,u"/usr/lib/ayusos/software-check.py"_s});
    };
    // Tray activation is a manual request to see fresh results. Reuse the
    // existing unprivileged checker; its shared consulta.lock protects an
    // ongoing timer, GUI check or package transaction. Keep launching the
    // Updates view even if a check is already running.
    auto openAndCheck=[&] {
        check();
        open();
    };
    menu.addAction(u"Abrir AyusOS Software"_s,&app,openAndCheck);
    menu.addAction(u"Comprobar"_s,&app,check);
    menu.addAction(u"Centro de Control"_s,&app,[] {
        QProcess::startDetached(u"/usr/bin/ayusos-control-center"_s,QStringList{});
    });
    QProcess operation, probe;
    const auto helper=u"/usr/lib/ayusos/software-restart"_s;
    auto* reminders=menu.addAction(u"Reinicios pendientes…"_s,&app,[] {
        QProcess::startDetached(u"/usr/bin/ayusos-software-tray"_s,{u"--review"_s});
    });
    auto* inspect=menu.addAction(u"Revisar servicios…"_s);
    auto* reboot=menu.addAction(u"Reiniciar el equipo…"_s);
    QString pending;
    bool engaged=false;
    auto enable=[&](bool ready) {
        reminders->setEnabled(ready);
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
        if (reason==QSystemTrayIcon::Trigger) openAndCheck();
    });
    QObject::connect(&tray,&QSystemTrayIcon::messageClicked,&app,openAndCheck);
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
