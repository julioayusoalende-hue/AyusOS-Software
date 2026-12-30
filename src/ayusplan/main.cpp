// SPDX-License-Identifier: GPL-3.0-or-later
#include "ayusplan.hpp"
#include "ayusconfigcontract.hpp"
#include "ayusmirrorfallback.hpp"
#include "pi/pacman_conf.hpp"

#include <QCoreApplication>
#include <QDir>
#include <QFileInfo>
#include <QProcess>
#include <QProcessEnvironment>
#include <QTemporaryDir>

#include <unistd.h>
#include <algorithm>
#include <cstdio>

namespace {
constexpr qsizetype kMaxOutput = 8 * 1024 * 1024;
struct Query {
    int code = -1;
    QByteArray output;
    QByteArray error;
    bool valid = false;
};

Query run(const QString& program, const QStringList& arguments, QProcessEnvironment env, int timeout) {
    QProcess process;
    process.setProcessEnvironment(env);
    process.setStandardInputFile(QProcess::nullDevice());
    process.start(program, arguments);
    if (!process.waitForStarted(5000) || !process.waitForFinished(timeout)) {
        process.kill();
        process.waitForFinished(5000);
        return {};
    }
    auto output = process.readAllStandardOutput();
    auto error = process.readAllStandardError();
    if (process.exitStatus() != QProcess::NormalExit || output.size() > kMaxOutput || error.size() > kMaxOutput)
        return {};
    return {process.exitCode(), std::move(output), std::move(error), true};
}

bool good(const Query& value) {
    return value.valid && value.code == 0 && value.error.trimmed().isEmpty();
}

bool same(const Query& first, const Query& second) {
    return good(first) && good(second) && first.output == second.output;
}

bool locked(const QString& path) {
    const QFileInfo lock(QDir(path).filePath(QStringLiteral("db.lck")));
    return lock.exists() || lock.isSymLink();
}

int emitResult(const QJsonObject& object, int exitCode) {
    const auto data = QJsonDocument(object).toJson(QJsonDocument::Compact);
    std::fwrite(data.constData(), 1, static_cast<std::size_t>(data.size()), stdout);
    std::fputc('\n', stdout);
    return exitCode;
}

int fail(const QString& code) {
    return emitResult({{QStringLiteral("protocol"),1}, {QStringLiteral("state"),QStringLiteral("unconfirmed")},
                       {QStringLiteral("reason"),code}}, 5);
}
}

int main(int argc, char** argv) {
    QCoreApplication app(argc, argv);
    // This executable is only a preview, with no privileged operation or
    // caller-selected commands/paths. Never run as root or act on its output.
    if (argc != 1 || geteuid() == 0) return fail(QStringLiteral("unprivileged-preview-only"));
    auto env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("PATH"),QStringLiteral("/usr/bin"));
    env.insert(QStringLiteral("LC_ALL"),QStringLiteral("C"));
    const QString conf = QStringLiteral("/usr/bin/pacman-conf");
    const QString pacman = QStringLiteral("/usr/bin/pacman");
    const auto configBefore = run(conf, {}, env, 10000);
    if (!good(configBefore))
        return fail(QStringLiteral("cannot-read-system"));
    const auto configText=configBefore.output.toStdString();
    const auto contract=ayusos::inspectResolvedConfig(configText);
    if (!contract) return fail(QStringLiteral("unsupported-resolved-config"));
    auto config = pi::pacman_conf::parse(configText);
    const auto identity=ayusos::configIdentity(configBefore.output,config.gpg_dir);
    auto actualDb = QString::fromStdString(config.db_path);
    if (config.root_dir != "/" || !QDir::isAbsolutePath(actualDb) || locked(actualDb))
        return fail(QStringLiteral("system-unavailable"));
    const QFileInfo localDir(QDir(actualDb).filePath(QStringLiteral("local")));
    const QFileInfo localVersion(QDir(localDir.filePath()).filePath(QStringLiteral("ALPM_DB_VERSION")));
    const auto localPath = localDir.canonicalFilePath();
    if (!localDir.isDir() || !localDir.isReadable() || localPath.isEmpty() ||
        !localVersion.isFile() || !localVersion.isReadable())
        return fail(QStringLiteral("cannot-read-system"));
    const auto localArgs=ayusos::localInventoryArguments(actualDb);
    const auto localBefore=run(pacman,localArgs,env,20000);
    if (!good(localBefore) || !ayusos::validLocalInventory(localBefore.output))
        return fail(QStringLiteral("cannot-read-system"));

    // checkupdates uses a separate, private sync DB (see checkupdates(8)),
    // pointing its local directory at the real read-only package inventory.
    QTemporaryDir tmp(QStringLiteral("/tmp/ayusos-plan-XXXXXX"));
    if (!tmp.isValid()) return fail(QStringLiteral("cannot-create-preview-db"));
    env.insert(QStringLiteral("CHECKUPDATES_DB"), tmp.path());
    const auto check = run(QStringLiteral("/usr/bin/checkupdates"), {QStringLiteral("--nocolor")}, env, 180000);
    if (!check.valid || (check.code != 0 && check.code != 2) ||
        (check.code == 2 && !check.output.trimmed().isEmpty()) || !check.error.trimmed().isEmpty()) {
        bool typed=check.valid && check.code!=0 && check.code!=2 && ayusos::indexRetrievalError(check.error.toStdString());
        if (check.valid && check.code!=0 && check.code!=2 && !typed) {
            // pacman-contrib intentionally hides the Pacman diagnostic. Only
            // on this exact wrapper failure reproduce its private DB refresh,
            // never the system DB, and never continue a failed preview.
            const auto lines=check.error.split('\n');
            const bool hidden=std::ranges::any_of(lines,[](const QByteArray& line) {
                return line.trimmed()=="==> ERROR: Cannot fetch updates" || line.trimmed()=="==> ERROR: Cannot fetch updates.";
            });
            if (hidden) {
                const auto probe=run(QStringLiteral("/usr/bin/fakeroot"),{QStringLiteral("--"),pacman,
                    QStringLiteral("-Sy"),QStringLiteral("--disable-sandbox-filesystem"),QStringLiteral("--dbpath"),tmp.path(),
                    QStringLiteral("--logfile"),QStringLiteral("/dev/null")},env,30000);
                typed=probe.valid && probe.code!=0 && ayusos::indexRetrievalError(probe.error.toStdString());
            }
        }
        return fail(typed ? QStringLiteral("repository-index-download") : QStringLiteral("cannot-refresh-preview-db"));
    }

    if (QFileInfo(QDir(tmp.path()).filePath(QStringLiteral("local"))).canonicalFilePath() != localPath)
        return fail(QStringLiteral("preview-local-db-mismatch"));

    config.db_path = tmp.path().toStdString();
    auto handle = pi::alpm::Handle::open(config);
    if (!handle) return fail(QStringLiteral("cannot-open-preview-db"));
    const auto plan = handle->plan(pi::alpm::Operation::Upgrade, {});
    if (!plan) return fail(QStringLiteral("cannot-plan-upgrade"));

    // The live database or config could have changed while computing the
    // preview. Do not silently use the result in that case.
    const auto localAfter = run(pacman, localArgs, env, 20000);
    const auto configAfter = run(conf, {}, env, 10000);
    if (locked(actualDb) || QFileInfo(localDir.filePath()).canonicalFilePath()!=localPath ||
        !same(localBefore,localAfter) || !same(configBefore,configAfter)
        || identity!=ayusos::configIdentity(configAfter.output,config.gpg_dir))
        return fail(QStringLiteral("system-changed"));

    auto result = ayusos::exactPlan(*plan, identity, ayusos::sha256(localBefore.output));
    if (!result) return fail(QStringLiteral("incomplete-package-identity"));
    QJsonArray configAttention;
    for (const auto& reason:contract->manualReasons) configAttention.append(QString::fromStdString(reason));
    result->insert(QStringLiteral("native_config_attention"),configAttention);
    return emitResult(*result, 0);
}
