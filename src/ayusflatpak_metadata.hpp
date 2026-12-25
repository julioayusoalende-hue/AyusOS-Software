// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

// Include GLib before Qt's signals macros.
#include <glib.h>
#include <QByteArray>
#include <QCryptographicHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QMap>
#include <QString>

#include <memory>
#include <optional>

namespace ayusos::flatpak {
struct Metadata {
    QString complete;
    QString permissions;
};
inline QString hash(const QJsonArray& rows) {
    return QString::fromLatin1(QCryptographicHash::hash(
        QJsonDocument(rows).toJson(QJsonDocument::Compact), QCryptographicHash::Sha256).toHex());
}

// Compare all metadata except a deliberately narrow set of descriptive or
// execution metadata keys. Unknown groups/keys count as potential permission
// changes, including future Flatpak permission types. This is a conservative
// difference detector, not a verdict that the software is safe.
inline bool descriptive(const QString& group, const QString& key) {
    if (group != QStringLiteral("Application") && group != QStringLiteral("Runtime")) return false;
    return key == QStringLiteral("command") || key == QStringLiteral("sdk")
        || key == QStringLiteral("tags");
}

inline std::optional<Metadata> fingerprints(GKeyFile* metadata) {
    if (!metadata) return std::nullopt;
    using Strv = std::unique_ptr<gchar*, decltype(&g_strfreev)>;
    using Str = std::unique_ptr<gchar, decltype(&g_free)>;
    gsize groupCount{};
    Strv groups(g_key_file_get_groups(metadata, &groupCount), &g_strfreev);
    if (!groups || groupCount == 0 || groupCount > 128) return std::nullopt;
    QMap<QString, QMap<QString, QString>> entries;
    qsizetype total = 0;
    for (gsize i = 0; i < groupCount; ++i) {
        const auto* rawGroup = groups.get()[i];
        if (!rawGroup || !g_utf8_validate(rawGroup, -1, nullptr)) return std::nullopt;
        const auto group = QString::fromUtf8(rawGroup);
        if (group.size() > 256 || entries.contains(group)) return std::nullopt;
        gsize keyCount{};
        Strv keys(g_key_file_get_keys(metadata, rawGroup, &keyCount, nullptr), &g_strfreev);
        if (!keys || keyCount > 1024) return std::nullopt;
        QMap<QString, QString> values;
        for (gsize j = 0; j < keyCount; ++j) {
            const auto* rawKey = keys.get()[j];
            if (!rawKey || !g_utf8_validate(rawKey, -1, nullptr)) return std::nullopt;
            const auto key = QString::fromUtf8(rawKey);
            Str value(g_key_file_get_value(metadata, rawGroup, rawKey, nullptr), &g_free);
            if (!value || !g_utf8_validate(value.get(), -1, nullptr) || values.contains(key)) return std::nullopt;
            const auto text = QString::fromUtf8(value.get());
            total += group.size() + key.size() + text.size();
            if (key.size() > 256 || text.size() > 65536 || total > 2 * 1024 * 1024) return std::nullopt;
            values.insert(key, text);
        }
        entries.insert(group, values);
    }
    QJsonArray all, permissions;
    for (auto g = entries.cbegin(); g != entries.cend(); ++g) {
        for (auto k = g.value().cbegin(); k != g.value().cend(); ++k) {
            const QJsonArray row{g.key(), k.key(), k.value()};
            all.append(row);
            if (!descriptive(g.key(), k.key())) permissions.append(row);
        }
    }
    if (all.isEmpty()) return std::nullopt;
    return Metadata{hash(all), hash(permissions)};
}
}
