// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "pi/alpm.hpp"

#include <QByteArray>
#include <QCryptographicHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QFile>
#include <QFileInfo>

#include <algorithm>
#include <optional>

namespace ayusos {
inline QString sha256(QByteArrayView bytes) {
    return QString::fromLatin1(QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex());
}

// Bind the public keyring used for package verification. libalpm still
// enforces its configured trust policy at commit, including revocations.
inline QString configIdentity(const QByteArray& config, const std::string& directory) {
    QFile ring(QString::fromStdString(directory)+QStringLiteral("/pubring.gpg"));
    const QFileInfo info(ring);
    if (!info.isFile() || info.isSymLink() || !ring.open(QIODevice::ReadOnly)) return {};
    constexpr qint64 limit=32*1024*1024;
    const auto data=ring.read(limit+1);
    if (data.isEmpty() || data.size()>limit || ring.error()!=QFile::NoError || !ring.atEnd()) return {};
    return sha256(config+QByteArray(1,'\0')+data);
}

inline bool validDigest(const QString& value) {
    static const QRegularExpression hex(QStringLiteral("^[0-9a-f]{64}$"));
    return hex.match(value).hasMatch();
}

inline bool validToken(const QString& value) {
    // All entries are structured data, never shell commands. Reject ambiguous
    // names, controls, whitespace, and arbitrary unbounded metadata.
    static const QRegularExpression token(QStringLiteral("^[A-Za-z0-9@._+~:-]{1,256}$"));
    return token.match(value).hasMatch() && !value.startsWith(u'-');
}

// A local-only Pacman query must not load the configured sync repositories:
// an absent sync index emits a warning even for an otherwise valid -Q.
// This fixed invocation only reads an already validated local DBPath;
// package and repository signature enforcement is separate and unchanged.
inline QStringList localInventoryArguments(const QString& dbPath) {
    return {QStringLiteral("--config"), QStringLiteral("/dev/null"),
            QStringLiteral("--root"), QStringLiteral("/"),
            QStringLiteral("--dbpath"), dbPath,
            QStringLiteral("--logfile"), QStringLiteral("/dev/null"), QStringLiteral("-Q")};
}

inline bool validLocalInventory(const QByteArray& inventory) {
    // pacman -Q emits exactly one name and version per line (C locale).
    // Keep the original bytes for the plan digest; no lossy normalization.
    if (inventory.isEmpty() || !inventory.endsWith('\n') || inventory.size()>8*1024*1024)
        return false;
    QSet<QByteArray> seen;
    const auto lines=inventory.chopped(1).split('\n');
    for (const auto& line:lines) {
        const auto sep=line.indexOf(' ');
        if (sep<=0 || sep==line.size()-1 || line.indexOf(' ',sep+1)>=0) return false;
        const auto name=line.left(sep);
        const auto version=line.mid(sep+1);
        if (!validToken(QString::fromLatin1(name)) || seen.contains(name) ||
            std::ranges::any_of(version,[](char c) {
                const auto byte=static_cast<unsigned char>(c);
                return byte<=32 || byte==127;
            })) return false;
        seen.insert(name);
    }
    return !seen.isEmpty();
}

// Canonical plan includes config and local database inventory digests, the
// exact incoming archive checksums/versions/architectures/repositories, old
// installed versions, removals, and all questions from libalpm. No mutation.
inline std::optional<QJsonObject> exactPlan(const pi::alpm::Plan& plan, const QString& configDigest,
                                            const QString& installedDigest) {
    if (!validDigest(configDigest) || !validDigest(installedDigest)
        || plan.add.size() > 20000 || plan.remove.size() > 20000) return std::nullopt;
    auto encode = [](auto rows, bool removing) -> std::optional<QJsonArray> {
        std::ranges::sort(rows, {}, &pi::alpm::Plan::Package::name);
        QJsonArray result;
        QSet<QString> seen;
        for (const auto& pkg : rows) {
            const auto name = QString::fromStdString(pkg.name);
            const auto version = QString::fromStdString(pkg.version);
            const auto old = QString::fromStdString(pkg.previous_version);
            const auto repo = QString::fromStdString(pkg.repository);
            const auto arch = QString::fromStdString(pkg.architecture);
            const auto digest = QString::fromStdString(pkg.sha256);
            if (!validToken(name) || !validToken(version) || !validToken(repo) ||
                !validToken(arch) || seen.contains(name) || (!old.isEmpty() && !validToken(old))
                || pkg.installed != !old.isEmpty()) return std::nullopt;
            if (removing ? (repo != QStringLiteral("local") || old != version || !digest.isEmpty())
                         : (repo == QStringLiteral("local") || !validDigest(digest))) return std::nullopt;
            seen.insert(name);
            result.append(QJsonArray{name, old, version, repo, arch, digest});
        }
        return result;
    };
    const auto adds = encode(plan.add, false);
    const auto removals = encode(plan.remove, true);
    if (!adds || !removals) return std::nullopt;
    // The ordered JSON array defines the protocol and hash input; never hash
    // a localized display string or a QJsonObject with unspecified key order.
    const QJsonArray canonical{1, configDigest, installedDigest, *adds, *removals,
                              static_cast<qint64>(plan.question_mask)};
    const auto digest = sha256(QJsonDocument(canonical).toJson(QJsonDocument::Compact));
    return QJsonObject{
        {QStringLiteral("protocol"), 1},
        {QStringLiteral("state"), QStringLiteral("ready")},
        {QStringLiteral("id"), digest},
        {QStringLiteral("plan"), canonical},
        {QStringLiteral("needs_attention"), plan.question_mask != 0 || !plan.remove.empty()},
        {QStringLiteral("download_bytes"), static_cast<qint64>(plan.download_size)}
    };
}
}
