// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QRegularExpression>
#include <QStringList>
#include <QVariantMap>
#include <QSet>

namespace ayusos {
// One ordinary scope per transaction. A mixed plan needs a joint executor.
inline QVariantMap nativeFlatpakSelection(const QVariantMap& status, const QVariantMap& report) {
    using namespace Qt::StringLiterals;
    if (status.value(u"state"_s).toString()!=u"ready"_s) return {};
    const auto groups=status.value(u"groups"_s).toMap();
    if (!groups.contains(u"packages"_s) || !groups.contains(u"aur"_s) || !groups.contains(u"flatpak"_s)
        || !groups.value(u"packages"_s).toList().isEmpty() || !groups.value(u"aur"_s).toList().isEmpty()
        || groups.value(u"flatpak"_s).toList().isEmpty()) return {};
    for (const auto& gate : {u"doctor"_s,u"cache"_s,u"repository_plan"_s,u"flatpak_plan"_s}) {
        if (report.value(gate).toMap().value(u"state"_s).toString()!=u"clear"_s) return {};
    }
    const auto repo=report.value(u"repository_plan"_s).toMap();
    if (!repo.contains(u"additions"_s) || !repo.contains(u"removals"_s)
        || repo.value(u"additions"_s).toInt()!=0 || repo.value(u"removals"_s).toInt()!=0) return {};
    const auto flat=report.value(u"flatpak_plan"_s).toMap();
    const auto scopes=flat.value(u"scopes"_s).toList();
    const auto news=report.value(u"arch_news"_s).toMap().value(u"state"_s).toString();
    if (news!=u"clear"_s && news!=u"attention"_s) return {};
    static const QRegularExpression hash(u"^[a-f0-9]{64}$"_s);
    static const QRegularExpression ref(u"^(app|runtime)/[A-Za-z0-9_.-]{1,256}/[A-Za-z0-9_.-]{1,128}/[A-Za-z0-9_.-]{1,128}$"_s);
    QStringList names;
    QString planId, selectedScope;
    QSet<QString> seen;
    for (const auto& scopeValue : scopes) {
        const auto scope=scopeValue.toMap();
        const auto name=scope.value(u"scope"_s).toString();
        const auto plan=scope.value(u"plan"_s).toList();
        if (seen.contains(name) || plan.size()!=4 || plan.at(0).toInt()!=1 || plan.at(1).toString()!=name
            || !scope.contains(u"needs_attention"_s) || scope.value(u"needs_attention"_s).toBool()
            || !hash.match(scope.value(u"id"_s).toString()).hasMatch()) return {};
        seen.insert(name);
        const auto operations=plan.at(3).toList();
        if (name!=u"user"_s && !name.startsWith(u"system:"_s)) return {};
        if (operations.isEmpty()) continue;
        if (!selectedScope.isEmpty() || (name!=u"user"_s && name!=u"system:default"_s)) return {};
        selectedScope=name;
        planId=scope.value(u"id"_s).toString();
        for (const auto& op : operations) {
            const auto row=op.toList();
            if (row.size()!=15 || row.at(0).toString()!=name || row.at(2).toString()!=u"update"_s
                || !ref.match(row.at(1).toString()).hasMatch() || !row.at(11).toBool() ||
                row.at(12).toBool() || row.at(13).toBool() || row.at(14).toBool()) return {};
            names << row.at(1).toString().section(u'/',1,1);
        }
    }
    if (planId.isEmpty() || names.isEmpty() || !seen.contains(u"user"_s) || !seen.contains(u"system:default"_s)
        || names.size()!=flat.value(u"operations"_s).toInt()) return {};
    return {{u"scope"_s,selectedScope},{u"id"_s,planId},{u"names"_s,names},{u"count"_s,static_cast<int>(names.size())}};
}
}
