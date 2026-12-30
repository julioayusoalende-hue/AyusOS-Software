// SPDX-License-Identifier: GPL-3.0-or-later
#include "backend.hpp"
#include "ayusnativeflatpak.hpp"
#include "helper/shared.hpp"
#include "iconprovider.hpp"
#include "icontheme.hpp"
#include "memory.hpp"
#include "process.hpp"

#include <QDateTime>
#include <QFile>
#include <QFileInfo>
#include <QIcon>
#include <QJsonDocument>
#include <QJsonObject>
#include <QQmlEngine>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QtConcurrent/QtConcurrentRun>

#include <algorithm>

using namespace Qt::StringLiterals;

namespace {
Backend* s_instance = nullptr;
}  // namespace

Backend::Backend(IconProvider* icons, QObject* parent)
  : QObject(parent), m_aur(&m_list), m_icons(icons) {
    Q_ASSERT(s_instance == nullptr);
    s_instance       = this;
    m_aurEnabled     = m_settings.value(u"aur/enabled"_s, false).toBool();
    m_flatpakEnabled = m_settings.value(u"flatpak/enabled"_s, false).toBool();
    m_appImagesEnabled = m_settings.value(u"appimage/enabled"_s, false).toBool();
    m_paruAvailable  = !QStandardPaths::findExecutable(u"paru"_s).isEmpty();

    connect(&m_transaction, &Transaction::finished, this, [this](bool) {
        // a Flatpak operation leaves the pacman databases alone
        if (m_transaction.isFlatpak()) {
            m_flatpak.refresh();
            // The native helper verifies actual deployed commits. Refresh all
            // sources afterwards, even after an interrupted or failed operation.
            if (m_transaction.isNativeAyusFlatpak()) {
                reload();
                checkAyusUpdates();
            }
        } else if (m_transaction.kind() != Transaction::RateMirrors) {
            // ranking the mirrors changes no package
            reload();
        }
    });
    connect(&m_flatpak, &FlatpakClient::iconsLoaded, this, [this](const IconIndex& index) { m_icons->setIndex(index, true); });
    connect(&m_appImages, &AppImageClient::iconsLoaded, this, [this](const IconIndex& index) { m_icons->setAppImageIndex(index); });
    m_checkUpdates.setProcessEnvironment(plainEnvironment());
    connect(&m_checkUpdates, &QProcess::finished, this, &Backend::onUpdatesChecked);

    // The shared AyusOS status is read without privileges. The actual updater remains
    // authoritative, including its confirmation and safety checks.
    connect(&m_ayusStatusReader, &QProcess::finished, this, [this](int code, QProcess::ExitStatus exit) {
        const auto data = m_ayusStatusReader.readAllStandardOutput();
        const auto result = QJsonDocument::fromJson(data);
        m_ayusUpdateStatus = {};
        if (code == 0 && exit == QProcess::NormalExit && result.isObject()
            && result.object().value(u"protocol"_s).toInt() == 1) {
            m_ayusUpdateStatus = result.object().toVariantMap();
        }
        // A tray/timer check runs in a separate process. Its bounded failure
        // hint is tied to the latest shared warning marker, not to an old count.
        const bool sharedIndexFailure=m_ayusUpdateStatus.value(u"state"_s).toString()==u"unconfirmed"_s
            && m_ayusUpdateStatus.value(u"failure"_s).toString()==u"repository-index-download"_s;
        const auto failureAt=m_ayusUpdateStatus.value(u"failure_at"_s).toLongLong();
        if (!ayusChecking() && m_transaction.state()!=Transaction::Running && m_transaction.state()!=Transaction::Planning) {
            if (sharedIndexFailure && (!m_ayusFailedAt || failureAt>m_ayusFailedAt || m_ayusIndexDownloadFailed))
                m_ayusIndexDownloadFailed=true;
            else if (!sharedIndexFailure) m_ayusIndexDownloadFailed=false;
        }
        // A failed manual check must not turn a previous empty cache into success.
        if (m_transaction.state() == Transaction::Running || m_transaction.state() == Transaction::Planning
            || ayusChecking() || (m_ayusFailedAt && m_ayusUpdateStatus.value(u"checked_at"_s).toLongLong() <= m_ayusFailedAt)) {
            m_ayusUpdateStatus = {};
        }
        if (m_ayusUpdateStatus.value(u"state"_s).toString()==u"ready"_s) m_ayusIndexDownloadFailed=false;
        if (!m_ayusPreflightReport.isEmpty() && m_ayusUpdateStatus != m_ayusPreflightInput) {
            m_ayusPreflightReport = {};
            emit ayusPreflightChanged();
        }
        applyAyusPackageVersions();
        emit ayusUpdateStatusChanged();
    });
    connect(&m_ayusStatusReader, &QProcess::errorOccurred, this, [this](QProcess::ProcessError) {
        m_ayusUpdateStatus = {};
        m_ayusIndexDownloadFailed=false;
        emit ayusUpdateStatusChanged();
    });
    connect(&m_ayusCheck, &QProcess::stateChanged, this, [this](QProcess::ProcessState) {
        emit ayusCheckingChanged();
    });
    connect(&m_ayusCheck, &QProcess::finished, this, [this](int code, QProcess::ExitStatus exit) {
        m_ayusFailedAt = (exit != QProcess::NormalExit || code != 0) ? QDateTime::currentSecsSinceEpoch() : 0;
        m_ayusIndexDownloadFailed=exit==QProcess::NormalExit && code==19;
        emit ayusUpdateStatusChanged();
        readAyusUpdateStatus();
    });
    connect(&m_ayusCheck, &QProcess::errorOccurred, this, [this](QProcess::ProcessError) {
        m_ayusFailedAt = QDateTime::currentSecsSinceEpoch();
        m_ayusIndexDownloadFailed=false;
        m_ayusUpdateStatus = {};
        emit ayusUpdateStatusChanged();
    });

    // Preflight is unprivileged and read-only; a timeout aborts only the checks,
    // never a running package transaction. A result from an outdated preview is discarded.
    m_ayusPreflightDeadline.setSingleShot(true);
    m_ayusPreflightDeadline.setInterval(420000);
    connect(&m_ayusPreflightDeadline, &QTimer::timeout, &m_ayusPreflightProcess, &QProcess::kill);
    connect(&m_ayusPreflightProcess, &QProcess::stateChanged, this, [this](QProcess::ProcessState) {
        emit ayusPreparingChanged();
    });
    connect(&m_ayusPreflightProcess, &QProcess::finished, this, [this](int code, QProcess::ExitStatus exit) {
        m_ayusPreflightDeadline.stop();
        const auto result = QJsonDocument::fromJson(m_ayusPreflightProcess.readAllStandardOutput());
        m_ayusPreflightReport = {};
        if (m_ayusPreflightInput != m_ayusUpdateStatus) {
            m_ayusPreflightReport.insert(u"error"_s, tr("La lista cambió. Comprueba las actualizaciones de nuevo."));
        } else if (exit == QProcess::NormalExit && code == 0 && result.isObject()
                   && result.object().value(u"protocol"_s).toInt() == 1) {
            m_ayusPreflightReport = result.object().toVariantMap();
        } else {
            m_ayusPreflightReport.insert(u"error"_s, tr("No se pudieron completar las comprobaciones."));
        }
        emit ayusPreflightChanged();
    });
    connect(&m_ayusPreflightProcess, &QProcess::errorOccurred, this, [this](QProcess::ProcessError) {
        m_ayusPreflightDeadline.stop();
        m_ayusPreflightReport = {{u"error"_s, tr("No se pudieron iniciar las comprobaciones.")}};
        emit ayusPreflightChanged();
    });

    m_ayusNewsDeadline.setSingleShot(true);
    m_ayusNewsDeadline.setInterval(30000);
    connect(&m_ayusNewsDeadline,&QTimer::timeout,&m_ayusNewsProcess,&QProcess::kill);
    connect(&m_ayusNewsProcess,&QProcess::stateChanged,this,[this](QProcess::ProcessState) {
        emit ayusPreparingChanged();
    });
    connect(&m_ayusNewsProcess,&QProcess::finished,this,[this](int code,QProcess::ExitStatus exit) {
        m_ayusNewsDeadline.stop();
        const auto result=QJsonDocument::fromJson(m_ayusNewsProcess.readAllStandardOutput()).object();
        auto news=m_ayusPreflightReport.value(u"arch_news"_s).toMap();
        if (code==0 && exit==QProcess::NormalExit && result.value(u"protocol"_s).toInt()==1
            && result.value(u"state"_s).toString()==u"acknowledged"_s
            && result.value(u"digest"_s).toString()==m_ayusNewsDigest
            && news.value(u"digest"_s).toString()==m_ayusNewsDigest
            && m_ayusPreflightInput==m_ayusUpdateStatus) {
            news.insert(u"state"_s,u"clear"_s);
            news.insert(u"message"_s,tr("Noticia de Arch confirmada."));
            m_ayusPreflightReport.insert(u"arch_news"_s,news);
            emit ayusPreflightChanged();
        } else {
            const auto reason=result.value(u"message"_s).toString();
            emit notice(reason.isEmpty()?tr("No se pudo confirmar la noticia. Compruébala de nuevo."):reason);
        }
    });
    connect(&m_ayusNewsProcess,&QProcess::errorOccurred,this,[this](QProcess::ProcessError) {
        m_ayusNewsDeadline.stop();
        emit notice(tr("No se pudo confirmar la noticia."));
    });

    connect(this,&Backend::ayusUpdateStatusChanged,this,&Backend::ayusNativeFlatpakChanged);
    connect(this,&Backend::ayusPreflightChanged,this,&Backend::ayusNativeFlatpakChanged);
    connect(this,&Backend::ayusCheckingChanged,this,&Backend::ayusNativeFlatpakChanged);
    connect(this,&Backend::ayusPreparingChanged,this,&Backend::ayusNativeFlatpakChanged);
    connect(this,&Backend::loadingChanged,this,&Backend::ayusNativeFlatpakChanged);
    connect(&m_transaction,&Transaction::stateChanged,this,&Backend::ayusNativeFlatpakChanged);
    connect(&m_updateNotice,&UpdateNotice::changed,this,&Backend::ayusNativeFlatpakChanged);

    m_ayusStatusPoll.setInterval(10000);
    connect(&m_ayusStatusPoll, &QTimer::timeout, this, &Backend::readAyusUpdateStatus);
    m_ayusStatusPoll.start();
    readAyusUpdateStatus();

    // A transaction touches the database many times; reload once things have settled,
    // and leave it to the transaction itself while one of ours is running.
    m_dbChanged.setSingleShot(true);
    m_dbChanged.setInterval(1500);
    connect(&m_dbWatcher, &QFileSystemWatcher::directoryChanged, &m_dbChanged, qOverload<>(&QTimer::start));
    connect(&m_dbChanged, &QTimer::timeout, this, [this] {
        // a transaction of ours reloads by itself when it ends
        if (m_transaction.state() != Transaction::Running && m_transaction.state() != Transaction::Planning) {
            reload();
        }
    });

    QFile pkglist(u":/qt/qml/CachyOS/PackageInstaller/pkglist.yaml"_s);
    if (pkglist.open(QIODevice::ReadOnly)) {
        m_curatedList = catalog::loadCurated(pkglist);
    } else {
        qWarning("pkglist.yaml is missing from the resources");
    }
    reload();
}

Backend::~Backend() {
    // paru keeps building after the app is gone, so leave its checkouts in place
    if (m_transaction.state() == Transaction::Running) {
        m_aur.keepCheckouts();
    }
}

Backend* Backend::create(QQmlEngine* /*qmlEngine*/, QJSEngine* /*jsEngine*/) {
    Q_ASSERT(s_instance != nullptr);
    QQmlEngine::setObjectOwnership(s_instance, QQmlEngine::CppOwnership);
    return s_instance;
}

void Backend::readAyusUpdateStatus() {
    if (m_ayusStatusReader.state() != QProcess::NotRunning || ayusChecking()) {
        return;
    }
    m_ayusStatusReader.setStandardErrorFile(QProcess::nullDevice());
    m_ayusStatusReader.start(u"/usr/bin/python3"_s, {u"-I"_s, QString::fromUtf8(AYUSOS_UPDATE_STATUS_PATH)});
}

bool Backend::openAyusReviews() {
    return QProcess::startDetached(u"/usr/bin/ayusos-control-center"_s, QStringList{});
}

bool Backend::openAyusMirrorRepair() {
    if (ayusChecking() || ayusPreparing() || m_ayusUpdateStatus.value(u"state"_s).toString()==u"busy"_s) return false;
    if (m_transaction.state()==Transaction::Finished) {
        if (!m_transaction.mirrorRepairSuggested()) return false;
    } else if (m_transaction.state()==Transaction::Idle) {
        const auto plan=m_ayusPreflightReport.value(u"repository_plan"_s).toMap();
        if (!m_ayusIndexDownloadFailed && !(plan.value(u"state"_s).toString()==u"failed"_s &&
            plan.value(u"reason"_s).toString()==u"repository-index-download"_s)) return false;
    } else return false;
    return QProcess::startDetached(u"/usr/bin/ayusos-control-center"_s,{u"--repair-official-mirrors"_s});
}

void Backend::checkAyusUpdates() {
    if (ayusChecking() || ayusPreparing() || m_transaction.state() == Transaction::Running || m_transaction.state() == Transaction::Planning
        || m_transaction.state() == Transaction::Confirm) {
        return;
    }
    m_ayusUpdateStatus = {};
    m_ayusPreflightReport = {};
    emit ayusPreflightChanged();
    m_ayusFailedAt = 0;
    m_ayusIndexDownloadFailed=false;
    emit ayusUpdateStatusChanged();
    m_ayusCheck.setStandardInputFile(QProcess::nullDevice());
    m_ayusCheck.setStandardOutputFile(QProcess::nullDevice());
    m_ayusCheck.setStandardErrorFile(QProcess::nullDevice());
    m_ayusCheck.start(u"/usr/bin/python3"_s, {u"-I"_s, u"/usr/lib/ayusos/software-check.py"_s});
}

void Backend::prepareAyusUpdate() {
    if (ayusPreparing() || ayusChecking() || m_loading ||
        m_ayusUpdateStatus.value(u"state"_s).toString() != u"ready"_s ||
        m_ayusUpdateStatus.value(u"count"_s).toInt() <= 0 ||
        m_transaction.state() != Transaction::Idle) {
        return;
    }
    m_ayusPreflightInput = m_ayusUpdateStatus;
    m_ayusPreflightReport = {};
    emit ayusPreflightChanged();
    m_updateNotice.check();
    m_ayusPreflightProcess.setStandardInputFile(QProcess::nullDevice());
    m_ayusPreflightProcess.setStandardErrorFile(QProcess::nullDevice());
    m_ayusPreflightProcess.start(u"/usr/bin/python3"_s, {u"-I"_s, QString::fromUtf8(AYUSOS_UPDATE_PREFLIGHT_PATH)});
    m_ayusPreflightDeadline.start();
}

void Backend::acknowledgeAyusNews() {
    // Called only by the explicit "He leído el aviso" action. The helper
    // fetches the official news again and binds this approval to its digest.
    if (ayusPreparing() || ayusChecking() || m_transaction.state()!=Transaction::Idle
        || m_ayusPreflightInput!=m_ayusUpdateStatus) return;
    const auto news=m_ayusPreflightReport.value(u"arch_news"_s).toMap();
    const auto digest=news.value(u"digest"_s).toString();
    static const QRegularExpression identity(u"^[a-f0-9]{64}$"_s);
    if (news.value(u"state"_s).toString()!=u"attention"_s || !identity.match(digest).hasMatch()) return;
    m_ayusNewsDigest=digest;
    m_ayusNewsProcess.setStandardInputFile(QProcess::nullDevice());
    m_ayusNewsProcess.setStandardErrorFile(QProcess::nullDevice());
    m_ayusNewsProcess.start(u"/usr/bin/python3"_s,{u"-I"_s,QString::fromUtf8(AYUSOS_UPDATE_PREFLIGHT_PATH),u"--ack-news"_s,digest});
    m_ayusNewsDeadline.start();
}
QVariantMap Backend::ayusNativeFlatpak() const {
    // A changed report or an unverified notice invalidates ordinary consent.
    if (m_loading || ayusPreparing() || ayusChecking() || m_transaction.state()!=Transaction::Idle
        || m_ayusPreflightInput!=m_ayusUpdateStatus || m_updateNotice.checking() || m_updateNotice.failed() || !m_updateNotice.text().isEmpty()) return {};
    return ayusos::nativeFlatpakSelection(m_ayusUpdateStatus,m_ayusPreflightReport);
}

void Backend::launchNativeAyusFlatpak() {
    // Actualizar todo is the sole explicit consent for an ordinary exact plan.
    const auto plan=ayusNativeFlatpak();
    if (plan.isEmpty()) return;
    m_transaction.prepareNativeAyusFlatpak(plan.value(u"names"_s).toStringList(),plan.value(u"id"_s).toString(),
        plan.value(u"tokens"_s).toStringList());
    m_transaction.confirm();
}

bool Backend::store(bool& member, bool value, const QString& key, void (Backend::*changed)()) {
    if (member == value) {
        return false;
    }
    member = value;
    m_settings.setValue(key, value);
    emit(this->*changed)();
    return true;
}

void Backend::setAurEnabled(bool enabled) {
    if (!store(m_aurEnabled, enabled, u"aur/enabled"_s, &Backend::aurEnabledChanged)) {
        return;
    }
    if (enabled) {
        m_aur.checkUpdates();
    } else {
        m_aur.clearUpdates();
        if (!m_selection.aur.isEmpty()) {
            m_selection.aur.clear();
            emit selectionChanged();
        }
    }
}

void Backend::setFlatpakEnabled(bool enabled) {
    if (!store(m_flatpakEnabled, enabled, u"flatpak/enabled"_s, &Backend::flatpakEnabledChanged)) {
        return;
    }
    if (enabled) {
        m_flatpak.refresh();
    } else {
        m_flatpak.clear();
    }
}

void Backend::setAppImagesEnabled(bool enabled) {
    if (store(m_appImagesEnabled, enabled, u"appimage/enabled"_s, &Backend::appImagesEnabledChanged) && enabled) {
        m_appImages.refresh();
        m_appImages.checkUpdates(false);
    }
}

QUrl Backend::takeStartupFile() {
    const auto file = std::exchange(m_startupFile, QUrl());
    emit startupFileChanged();
    return file;
}

void Backend::installFlatpak(const QString& id) {
    if (m_flatpakEnabled) {
        m_transaction.prepareFlatpak(Transaction::FlatpakInstall, {m_flatpak.title(id)}, m_flatpak.installArguments(id));
    }
}

void Backend::removeFlatpak(const QString& key) {
    if (m_flatpakEnabled) {
        m_transaction.prepareFlatpak(Transaction::FlatpakRemove, {m_flatpak.installedTitle(key)}, m_flatpak.removeArguments(key),
            m_flatpak.cleanupArguments(key));
    }
}

void Backend::updateFlatpaks() {
    if (m_flatpakEnabled) {
        m_transaction.prepareFlatpak(Transaction::FlatpakUpdate, {}, {u"update"_s, u"--noninteractive"_s});
    }
}

void Backend::addFlathub() {
    if (m_flatpakEnabled && m_flatpak.available()) {
        m_transaction.prepareFlatpak(Transaction::FlatpakSetup, {u"Flathub"_s},
            {u"remote-add"_s, u"--system"_s, u"--if-not-exists"_s, u"flathub"_s, u"https://dl.flathub.org/repo/flathub.flatpakrepo"_s});
    }
}

void Backend::reload() {
    if (m_loading) {
        m_reloadQueued = true;
        return;
    }
    m_loading = true;
    emit loadingChanged();
    // build the theme index with the package list in the background,
    // doesn't need to know context from GUI thread
    // Plasma's platform theme gives no fallback paths, its own icon engine searches the pixmaps
    auto fallbackPaths = QIcon::fallbackSearchPaths() + QStandardPaths::locateAll(QStandardPaths::GenericDataLocation, u"pixmaps"_s, QStandardPaths::LocateDirectory);
    fallbackPaths.removeDuplicates();
    const icontheme::Theme theme{
        .name          = QIcon::themeName(),
        .searchPaths   = QIcon::themeSearchPaths(),
        .fallbackPaths = fallbackPaths,
    };
    QtConcurrent::run([theme] { return std::pair{catalog::load(), icontheme::appIcons(theme)}; })
        .then(this, [this](std::pair<std::expected<catalog::LoadResult, QString>, QHash<QString, QString>> loaded) {
            m_icons->setThemeIndex(std::move(loaded.second));
            onLoaded(std::move(loaded.first));
        });
}

void Backend::onLoaded(std::expected<catalog::LoadResult, QString> result) {
    if (result) {
        m_error = result->packages.packages().isEmpty() ? tr("The pacman databases are empty. Refresh them with a system update.") : QString();
        if (m_dbWatcher.directories().isEmpty()) {
            m_dbWatcher.addPaths({result->dbPath + u"/local"_s, result->dbPath + u"/sync"_s});
        }
        m_updateNotice.setDatabase(result->dbPath, result->repos);
        m_icons->setIndex(std::move(result->icons));
        m_packages.replace([&] { m_list = std::move(result->packages); });
        applyKnownUpdates();
    } else {
        m_error = result.error();
        m_packages.replace([&] { m_list = {}; });
    }
    // the databases as libalpm parsed them, and the previous package list
    releaseFreedMemory();

    QList<CuratedSection> curated;
    for (const auto& section : std::as_const(m_curatedList.sections)) {
        CuratedSection shown{.title = section.title, .names = {}};
        for (const auto& name : section.names) {
            if (const auto* pkg = m_list.find(name); pkg != nullptr && !pkg->foreign()) {
                shown.names << name;
            }
        }
        if (!shown.names.isEmpty()) {
            curated << shown;
        }
    }
    if (curated != m_curated) {
        m_curated = std::move(curated);
        emit curatedChanged();
    }
    m_aur.refreshInstalled();
    if (m_selection.prune(m_list)) {
        emit selectionChanged();
    }

    m_loading = false;
    ++m_revision;
    emit loadingChanged();
    emit revisionChanged();

    if (m_reloadQueued) {
        m_reloadQueued = false;
        reload();
        return;
    }
    // let the first frame through before starting processes and network requests
    QTimer::singleShot(0, this, &Backend::refreshSources);
}

void Backend::applyKnownUpdates() {
    // The sync databases only know what the last refresh saw. Until checkupdates has
    // answered again, its previous answer still holds for all that was not updated since.
    m_newVersions.removeIf([this](const std::pair<const QString&, QString&>& update) {
        const auto* pkg = m_list.find(update.first);
        return pkg == nullptr || !pkg->installed() || alpmdb::vercmp(pkg->installedVersion, update.second) >= 0;
    });
    if (!m_newVersions.isEmpty()) {
        markUpdates(m_newVersions);
    }
}

void Backend::markUpdates(const QHash<QString, QString>& newVersions) {
    if (const auto rows = m_list.applyUpdates(newVersions)) {
        m_packages.updated(rows->first, rows->second);
    }
}

void Backend::refreshSources() {
    const bool first = !std::exchange(m_loadedOnce, true);
    // paru may have been installed or removed, by this app or outside of it
    if (const bool paru = !QStandardPaths::findExecutable(u"paru"_s).isEmpty(); paru != m_paruAvailable) {
        m_paruAvailable = paru;
        emit paruAvailableChanged();
    }
    // also when the flatpak package itself was just installed or removed
    const bool flatpakChanged = m_flatpak.available() == QStandardPaths::findExecutable(u"flatpak"_s).isEmpty();
    if (m_flatpakEnabled && !m_flatpak.loading() && (first || flatpakChanged)) {
        m_flatpak.refresh();
    }
    if (m_appImagesEnabled) {
        m_appImages.refresh();  // cheap, and notices fuse2 being installed
        m_appImages.checkUpdates(false);
    }
    // only after the opt-in: the names of the installed packages are sent to the AUR
    if (m_aurEnabled) {
        m_aur.checkUpdates();
    }
    // every package operation ends in a reload; the notices change far less often
    m_updateNotice.check(std::chrono::minutes(10));
    // The tray has already requested the shared, locked AyusOS check.
    // Avoid a second checkupdates process when constructing its window.
    if (first && m_startupFromTray) {
        applyAyusPackageVersions();
    } else {
        checkUpdates();
    }
}

void Backend::applyAyusPackageVersions() {
    // The Updates view uses this same authenticated, committed status. For
    // package cards in a tray-launched window, reuse its native package rows.
    // "NoVersion" is a user preference; do not guess versions if it is set.
    if (!m_startupFromTray || m_loading ||
        m_ayusUpdateStatus.value(u"state"_s).toString() != u"ready"_s) return;
    const auto rows = m_ayusUpdateStatus.value(u"groups"_s).toMap().value(u"packages"_s).toList();
    QHash<QString, QString> versions;
    for (const auto& row : rows) {
        const auto fields = row.toString().split(u' ', Qt::SkipEmptyParts);
        if (fields.size() != 4 || fields.at(2) != u"->"_s) return;
        versions.insert(fields.at(0), fields.at(3));
    }
    markUpdates(versions);
    if (m_newVersions != versions) {
        m_newVersions = std::move(versions);
        ++m_revision;
        emit revisionChanged();
    }
}

void Backend::checkUpdates() {
    if (m_checkUpdates.state() != QProcess::NotRunning) {
        m_checkOutdated = true;
        return;
    }
    const auto program = QStandardPaths::findExecutable(u"checkupdates"_s);
    if (program.isEmpty()) {
        return;  // pacman-contrib is optional; the local sync databases are used as they are
    }
    m_checkingUpdates = true;
    emit checkingUpdatesChanged();
    m_checkUpdates.start(program, {u"--nocolor"_s});
}

void Backend::onUpdatesChecked(int exitCode, QProcess::ExitStatus status) {
    m_checkingUpdates = false;
    emit checkingUpdatesChanged();
    if (std::exchange(m_checkOutdated, false)) {
        // started before the last reload: its answer may name packages that were updated since
        if (!m_loading) {
            checkUpdates();
        }
        return;
    }
    // checkupdates: 0 = updates listed, 2 = no updates, anything else = failure (keep the local view)
    if (status != QProcess::NormalExit || (exitCode != 0 && exitCode != 2) || m_loading) {
        return;
    }
    QHash<QString, QString> versions;
    for (const auto& line : QString::fromUtf8(m_checkUpdates.readAllStandardOutput()).split(u'\n', Qt::SkipEmptyParts)) {
        // "name 1.0-1 -> 1.1-1"
        if (const auto fields = line.split(u' ', Qt::SkipEmptyParts); fields.size() == 4) {
            versions.insert(fields.at(0), fields.at(3));
        }
    }
    markUpdates(versions);
    m_newVersions = std::move(versions);
    ++m_revision;
    emit revisionChanged();
}

Package Backend::package(const QString& name) const {
    const auto* pkg = m_list.find(name);
    return pkg == nullptr ? Package{} : *pkg;
}

bool Backend::isSelected(const QString& name) const {
    return m_selection.install.contains(name) || m_selection.remove.contains(name);
}

void Backend::toggleSelected(const QString& name) {
    if (m_selection.install.removeOne(name) || m_selection.remove.removeOne(name)) {
        emit selectionChanged();
        return;
    }
    const auto* pkg = m_list.find(name);
    if (pkg == nullptr || (!pkg->installed() && pkg->foreign())) {
        return;
    }
    (pkg->installed() ? m_selection.remove : m_selection.install) << name;
    emit selectionChanged();
}

bool Backend::isAurSelected(const QString& name) const {
    return m_selection.remove.contains(name) || std::ranges::contains(m_selection.aur, name, &AurPackage::name);
}

void Backend::toggleAurSelected(const AurPackage& pkg) {
    if (pkg.installed) {
        toggleSelected(pkg.name);
        return;
    }
    if (m_selection.aur.removeIf([&pkg](const AurPackage& entry) { return entry.name == pkg.name; }) == 0) {
        if (pkg.inRepos || !m_aurEnabled || m_list.find(pkg.name) != nullptr || isSelected(pkg.name)) {
            return;
        }
        m_selection.aur << pkg;
    }
    emit selectionChanged();
}

void Backend::clearSelection() {
    if (selectedCount() == 0) {
        return;
    }
    m_selection = {};
    emit selectionChanged();
}

void Backend::installSelected() {
    installMany(m_selection.install);
}

void Backend::removeSelected() {
    removeMany(m_selection.remove);
}

void Backend::install(const QString& name) {
    installMany({name});
}

void Backend::installMany(const QStringList& names) {
    QList<Addon> companions;
    for (const auto& name : names) {
        for (const auto& companion : m_curatedList.companions.value(name)) {
            if (const auto* pkg = m_list.find(companion); pkg && !pkg->foreign() && !pkg->installed() && !names.contains(companion)
                && !std::ranges::contains(companions, companion, &Addon::name)) {
                companions.append({companion, pkg->summary, true});
            }
        }
    }
    if (!names.isEmpty()) {
        m_transaction.prepare(Transaction::Install, names, companions);
    }
}

void Backend::remove(const QString& name) {
    removeMany({name});
}

void Backend::removeMany(const QStringList& names) {
    QStringList targets;
    for (const auto& name : names) {
        if (const auto* pkg = m_list.find(name); pkg != nullptr && pkg->installed() && !targets.contains(name)) {
            targets << name;
        }
    }
    if (!targets.isEmpty()) {
        m_transaction.prepare(Transaction::Remove, targets);
    }
}

void Backend::upgradeAll() {
    // a notice may have been published since the last look; the dialog waits for the answer
    m_updateNotice.check();
    m_transaction.prepare(Transaction::Upgrade, {});
}

bool Backend::canRateMirrors() const {
    return QFileInfo(QString::fromLatin1(helper::kRateMirrors)).isExecutable();
}

void Backend::rateMirrors() {
    if (canRateMirrors()) {
        m_transaction.prepare(Transaction::RateMirrors, {});
    }
}

void Backend::installFromAur(const QString& name) {
    installManyFromAur({name});
}

void Backend::installManyFromAur(const QStringList& names) {
    if (m_aurEnabled && m_paruAvailable && !names.isEmpty()) {
        const auto directories = m_aur.buildDirectories(names);
        if (!directories) {
            emit notice(directories.error());
            return;
        }
        const auto reviewed = m_aur.reviewedPlan(names);
        if (!reviewed) {
            emit notice(reviewed.error());
            return;
        }
        m_transaction.prepareAur(names, *directories, m_aur.buildWorkingDirectory(),
            [this, names, proposal=*reviewed, paths=*directories]() -> QString {
                const auto current = m_aur.reviewedPlan(names);
                if (!current) return current.error();
                const auto checkout = m_aur.buildDirectories(names);
                if (!checkout || *checkout != paths || *current != proposal)
                    return tr("La propuesta de AUR ha cambiado. Vuelve a revisar las recetas.");
                return {};
            });
    }
}

void Backend::configureSchedule(const QString& hours) {
    if (m_schedule.value(u"busy"_s).toBool()) return;
    auto* job=new QProcess(this);
    m_schedule.insert(u"busy"_s,true);
    emit scheduleChanged();
    auto done=[this,job](bool ok) {
        m_schedule=ok ? QJsonDocument::fromJson(job->readAllStandardOutput()).object().toVariantMap() : QVariantMap{};
        job->deleteLater();
        emit scheduleChanged();
    };
    connect(job,&QProcess::finished,this,[done](int code,QProcess::ExitStatus status) {
        done(!code && status==QProcess::NormalExit);
    });
    connect(job,&QProcess::errorOccurred,this,[done](QProcess::ProcessError error) {
        if (error==QProcess::FailedToStart) done(false);
    });
    job->start(u"/usr/lib/ayusos/software-schedule"_s,QStringList{hours});
}
