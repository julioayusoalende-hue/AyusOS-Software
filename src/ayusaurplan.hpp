// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QCryptographicHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QStringList>
#include <QSet>

#include <algorithm>
#include <optional>
#include <vector>

namespace ayusos {
struct ReviewedAurRecipe {
    QString name;
    QString pkgbase;
    QString installedVersion;
    QString proposedVersion;
    QString checkoutVersion;
    QString commit;
    QString treeDigest;
    QStringList dependencies;
    bool tracksMovingSource=false;
};
inline bool aurToken(const QString& value) {
    static const QRegularExpression token(QStringLiteral("^[A-Za-z0-9@._+~:-]{1,256}$"));
    return token.match(value).hasMatch() && !value.startsWith(u'-');
}
inline std::optional<QJsonObject> reviewedAurIdentity(std::vector<ReviewedAurRecipe> recipes) {
    if (recipes.empty() || recipes.size()>60) return std::nullopt;
    std::ranges::sort(recipes,{},&ReviewedAurRecipe::name);
    QSet<QString> names;
    QJsonArray rows;
    bool moving=false;
    static const QRegularExpression commit(QStringLiteral("^(?:[a-f0-9]{40}|[a-f0-9]{64})$"));
    static const QRegularExpression digest(QStringLiteral("^[a-f0-9]{64}$"));
    for (auto& r : recipes) {
        if (names.contains(r.name) || !aurToken(r.name) || !aurToken(r.pkgbase)
            || !aurToken(r.proposedVersion) || !aurToken(r.checkoutVersion)
            || (!r.installedVersion.isEmpty() && !aurToken(r.installedVersion))
            || r.proposedVersion!=r.checkoutVersion
            || !commit.match(r.commit).hasMatch() || !digest.match(r.treeDigest).hasMatch()) return std::nullopt;
        names.insert(r.name);
        r.dependencies.removeDuplicates();
        r.dependencies.sort();
        if (r.dependencies.size()>60) return std::nullopt;
        QJsonArray deps;
        for (const auto& dep : r.dependencies) {
            if (!aurToken(dep)) return std::nullopt;
            deps.append(dep);
        }
        moving=moving||r.tracksMovingSource;
        rows.append(QJsonArray{r.name,r.pkgbase,r.installedVersion,r.proposedVersion,
            r.checkoutVersion,r.commit,r.treeDigest,deps,r.tracksMovingSource});
    }
    for (const auto& r:recipes)
        for (const auto& dep:r.dependencies)
            if (!names.contains(dep)) return std::nullopt;
    const QJsonArray canonical{1,rows};
    const auto id=QString::fromLatin1(QCryptographicHash::hash(
        QJsonDocument(canonical).toJson(QJsonDocument::Compact),QCryptographicHash::Sha256).toHex());
    return QJsonObject{{QStringLiteral("protocol"),1},{QStringLiteral("id"),id},
        {QStringLiteral("plan"),canonical},{QStringLiteral("moving_source"),moving}};
}
}
