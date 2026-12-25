// SPDX-License-Identifier: GPL-3.0-or-later
#include <flatpak.h>
#include "ayusflatpak_metadata.hpp"

#include <QCoreApplication>
#include <QDir>
#include <QFileInfo>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSet>

#include <cstdio>
#include <memory>
#include <unistd.h>

namespace {
template <class T> using Object = std::unique_ptr<T, decltype(&g_object_unref)>;
using Array = std::unique_ptr<GPtrArray, decltype(&g_ptr_array_unref)>;
using Str = std::unique_ptr<gchar, decltype(&g_free)>;

struct Error {
    GError* value = nullptr;
    ~Error() { if (value) g_error_free(value); }
};

QString diagnostic;
QString nativeDomain;
int nativeCode=0;
void diagnose(const char* code, const Error* error=nullptr) {
    diagnostic=QString::fromLatin1(code);
    if (error && error->value) {
        nativeDomain=QString::fromLatin1(g_quark_to_string(error->value->domain));
        nativeCode=error->value->code;
    }
}

using Metadata = ayusos::flatpak::Metadata;
using ayusos::flatpak::fingerprints;

QString string(const char* raw) {
    return raw && g_utf8_validate(raw, -1, nullptr) ? QString::fromUtf8(raw) : QString();
}
bool checksum(const QString& value) {
    static const QRegularExpression hex(QStringLiteral("^[a-f0-9]{64}$"));
    return hex.match(value).hasMatch();
}
bool idToken(const QString& v) {
    static const QRegularExpression re(QStringLiteral("^[A-Za-z0-9_.-]{1,256}$"));
    return re.match(v).hasMatch();
}
bool refToken(const QString& v) {
    static const QRegularExpression re(QStringLiteral("^(app|runtime)/[A-Za-z0-9_.-]{1,256}/[A-Za-z0-9_.-]{1,128}/[A-Za-z0-9_.-]{1,128}$"));
    return re.match(v).hasMatch();
}

struct Installed {
    QString commit;
    QString origin;
    bool operator==(const Installed&) const = default;
};
using Inventory = QMap<QString, Installed>;

std::optional<Inventory> inventory(FlatpakInstallation* installation) {
    Error error;
    Array refs(flatpak_installation_list_installed_refs(installation, nullptr, &error.value), &g_ptr_array_unref);
    if (!refs || refs->len > 20000) { diagnose("installed-ref-query",&error); return std::nullopt; }
    Inventory result;
    for (guint i = 0; i < refs->len; ++i) {
        auto* ref = FLATPAK_INSTALLED_REF(g_ptr_array_index(refs.get(), i));
        Str formatted(flatpak_ref_format_ref(FLATPAK_REF(ref)), &g_free);
        const auto name = string(formatted.get());
        const auto commit = string(flatpak_ref_get_commit(FLATPAK_REF(ref)));
        const auto origin = string(flatpak_installed_ref_get_origin(ref));
        if (!refToken(name) || !checksum(commit) || !idToken(origin) || result.contains(name)) {
            diagnose("installed-ref-identity");
            return std::nullopt;
        }
        result.insert(name, {commit, origin});
    }
    return result;
}

struct Preview {
    FlatpakInstallation* installation{};
    Inventory installed;
    QString scope;
    QMap<QString, QJsonArray> rows;
    bool captured = false;
    bool valid = true;
    bool attention = false;
    bool special = false;
    QString approved;
    bool preAuthMatched = false;
    bool readyMatched = false;
    bool operationFailed = false;
};

QJsonObject scopeReport(const Preview& p) {
    QJsonArray installedRows, operations;
    for (auto it=p.installed.cbegin(); it!=p.installed.cend(); ++it)
        installedRows.append(QJsonArray{it.key(), it.value().commit, it.value().origin});
    for (auto it=p.rows.cbegin(); it!=p.rows.cend(); ++it) operations.append(it.value());
    const QJsonArray canonical{1, p.scope, ayusos::flatpak::hash(installedRows), operations};
    return QJsonObject{{QStringLiteral("scope"),p.scope},
                       {QStringLiteral("id"),ayusos::flatpak::hash(canonical)},
                       {QStringLiteral("plan"),canonical},
                       {QStringLiteral("needs_attention"),p.attention}};
}

bool captureRows(FlatpakTransaction* transaction, Preview& p) {
    p.rows.clear();
    p.captured = true;
    p.valid = true;
    p.attention = false;
    auto* list = flatpak_transaction_get_operations(transaction);
    for (auto* l = list; l; l = l->next) {
        auto* op = FLATPAK_TRANSACTION_OPERATION(l->data);
        const auto type = flatpak_transaction_operation_get_operation_type(op);
        // No rebase, removal, or bundle installation is silently accepted.
        if (type != FLATPAK_TRANSACTION_OPERATION_UPDATE && type != FLATPAK_TRANSACTION_OPERATION_INSTALL) {
            diagnose("special-operation");
            p.valid = false;
            p.special = true;
            break;
        }
        const auto ref = string(flatpak_transaction_operation_get_ref(op));
        const auto remote = string(flatpak_transaction_operation_get_remote(op));
        const auto commit = string(flatpak_transaction_operation_get_commit(op));
        if (!refToken(ref) || !idToken(remote) || !checksum(commit) || p.rows.contains(ref)) { diagnose("operation-identity"); p.valid = false; break; }
        const auto previous = p.installed.value(ref);
        const auto nextMeta = fingerprints(flatpak_transaction_operation_get_metadata(op));
        const auto oldMeta = fingerprints(flatpak_transaction_operation_get_old_metadata(op));
        const bool updating = type == FLATPAK_TRANSACTION_OPERATION_UPDATE;
        if (!nextMeta || (updating && (!p.installed.contains(ref) || !oldMeta))) {
            diagnose(!nextMeta ? "new-metadata" : !p.installed.contains(ref) ? "previous-ref-not-found" : "old-metadata");
            p.valid = false; break;
        }
        Error error;
        Object<FlatpakRemote> repo(flatpak_installation_get_remote_by_name(p.installation, remote.toUtf8().constData(),
                                    nullptr, &error.value), &g_object_unref);
        if (!repo) { diagnose("remote-query",&error); p.valid = false; break; }
        Str url(flatpak_remote_get_url(repo.get()), &g_free);
        if (!url || string(url.get()).isEmpty()) { diagnose("remote-url"); p.valid = false; break; }
        const bool signedRemote = flatpak_remote_get_gpg_verify(repo.get());
        const bool permissionsChanged = !oldMeta || oldMeta->permissions != nextMeta->permissions;
        const bool requiresAuth = flatpak_transaction_operation_get_requires_authentication(op);
        const bool attention = !updating || permissionsChanged || !signedRemote ||
            previous.origin != remote || requiresAuth;
        p.attention = p.attention || attention;
        p.rows.insert(ref, QJsonArray{p.scope, ref, QString::fromLatin1(updating ? "update" : "install"),
                     remote, previous.commit, commit,
                     oldMeta ? oldMeta->complete : QString(), nextMeta->complete,
                     oldMeta ? oldMeta->permissions : QString(), nextMeta->permissions,
                     ayusos::flatpak::hash(QJsonArray{string(url.get())}), signedRemote, permissionsChanged, attention, requiresAuth});
    }
    g_list_free_full(list, g_object_unref);
    return p.valid && !p.special;
}

bool exactMatch(const Preview& state) {
    // First native executor accepts only ordinary user updates. New permissions,
    // deps/remotes, auth prompts or EOL changes still require explicit handling.
    return !state.approved.isEmpty() && !state.attention && !state.special &&
        !state.rows.isEmpty() && scopeReport(state).value(QStringLiteral("id")).toString()==state.approved;
}

gboolean capture(FlatpakTransaction* transaction, gpointer data) {
    auto& state=*static_cast<Preview*>(data);
    if (!captureRows(transaction,state)) return FALSE;
    if (state.approved.isEmpty()) return FALSE; // preview-only: abort before deployment
    const auto now=inventory(state.installation);
    state.preAuthMatched=now && *now==state.installed && exactMatch(state);
    return state.preAuthMatched;
}

gboolean ready(FlatpakTransaction* transaction, gpointer data) {
    auto& state=*static_cast<Preview*>(data);
    if (state.approved.isEmpty() || !state.preAuthMatched || !captureRows(transaction,state)) return FALSE;
    const auto now=inventory(state.installation);
    state.readyMatched=now && *now==state.installed && exactMatch(state);
    return state.readyMatched;
}

gboolean operationError(FlatpakTransaction*, FlatpakTransactionOperation*, GError*,
                       FlatpakTransactionErrorDetails, gpointer data) {
    static_cast<Preview*>(data)->operationFailed=true;
    return FALSE; // never silently continue after a failed operation
}

gboolean noRemote(FlatpakTransaction*, gint, gchar*, gchar*, gchar*, gpointer data) {
    static_cast<Preview*>(data)->special = true;
    return FALSE;
}
gint chooseRemote(FlatpakTransaction*, gchar*, gchar*, GStrv remotes, gpointer data) {
    if (remotes && remotes[0] && !remotes[1]) return 0;
    static_cast<Preview*>(data)->special = true;
    return -1;
}
gboolean noRebase(FlatpakTransaction*, gchar*, gchar*, gchar*, gchar*, GStrv, gpointer data) {
    static_cast<Preview*>(data)->special = true;
    return FALSE;
}


std::optional<QJsonObject> preview(FlatpakInstallation* installation, const QString& approved={}) {
    flatpak_installation_set_no_interaction(installation, TRUE);
    const auto id = string(flatpak_installation_get_id(installation));
    if (!idToken(id)) { diagnose("installation-id"); return std::nullopt; }
    const auto scope = flatpak_installation_get_is_user(installation) ? QStringLiteral("user") : QStringLiteral("system:") + id;
    const auto before = inventory(installation);
    if (!before) return std::nullopt;
    // New installations with zero deployed refs may have no remote
    // summary yet. Prove the inventory is empty twice. Never reinterpret
    // a query error on an existing deployment as "up to date".
    if (before->isEmpty()) {
        if (!approved.isEmpty() || inventory(installation)!=before) return std::nullopt;
        return scopeReport(Preview{.installation=installation, .installed=*before, .scope=scope, .approved=approved});
    }
    Error error;
    Array updates(flatpak_installation_list_installed_refs_for_update(installation, nullptr, &error.value), &g_ptr_array_unref);
    if (!updates || updates->len > 20000) { diagnose("updates-query",&error); return std::nullopt; }
    Preview state{.installation=installation, .installed=*before, .scope=scope, .approved=approved};
    if (!approved.isEmpty() && (updates->len==0 || (scope!=QStringLiteral("user") && scope!=QStringLiteral("system:default")))) return std::nullopt;
    if (updates->len > 0) {
        Object<FlatpakTransaction> tx(flatpak_transaction_new_for_installation(installation, nullptr, &error.value), &g_object_unref);
        if (!tx) { diagnose("transaction-creation",&error); return std::nullopt; }
        g_object_set(G_OBJECT(tx.get()), "no-interaction", TRUE, nullptr);
        flatpak_transaction_set_no_deploy(tx.get(), approved.isEmpty());
        flatpak_transaction_set_disable_prune(tx.get(), TRUE);
        g_signal_connect(tx.get(), "ready-pre-auth", G_CALLBACK(capture), &state);
        g_signal_connect(tx.get(), "ready", G_CALLBACK(ready), &state);
        g_signal_connect(tx.get(), "operation-error", G_CALLBACK(operationError), &state);
        g_signal_connect(tx.get(), "add-new-remote", G_CALLBACK(noRemote), &state);
        g_signal_connect(tx.get(), "choose-remote-for-ref", G_CALLBACK(chooseRemote), &state);
        g_signal_connect(tx.get(), "end-of-lifed-with-rebase", G_CALLBACK(noRebase), &state);
        for (guint i = 0; i < updates->len; ++i) {
            auto* ref = FLATPAK_REF(g_ptr_array_index(updates.get(), i));
            Str name(flatpak_ref_format_ref(ref), &g_free);
            if (!name || !refToken(string(name.get())) ||
                !flatpak_transaction_add_update(tx.get(), name.get(), nullptr, nullptr, &error.value)) { diagnose("transaction-add-update",&error); return std::nullopt; }
        }
        const bool ok = flatpak_transaction_run(tx.get(), nullptr, &error.value);
        if (approved.isEmpty()) {
            if (ok || !state.captured || !state.valid || state.special
                || !error.value || !g_error_matches(error.value, FLATPAK_ERROR, FLATPAK_ERROR_ABORTED)) {
                if (diagnostic.isEmpty()) diagnose(ok ? "preview-returned-success" :
                    !state.captured ? "preview-no-ready" : state.special ? "preview-special" : "preview-unexpected-error",&error);
                return std::nullopt;
            }
        } else {
            if (!ok || !state.preAuthMatched || !state.readyMatched || state.operationFailed ||
                !state.valid || state.special || !exactMatch(state)) {
                if (diagnostic.isEmpty()) diagnose("apply-not-confirmed",&error);
                return std::nullopt;
            }
        }
    }
    const auto after = inventory(installation);
    if (!after) return std::nullopt;
    auto expected=*before;
    if (!approved.isEmpty()) {
        for (auto it=state.rows.cbegin();it!=state.rows.cend();++it) {
            const auto& row=it.value();
            if (row.at(2).toString()!=QStringLiteral("update") || !expected.contains(it.key())) return std::nullopt;
            expected[it.key()].commit=row.at(5).toString();
        }
    }
    if (*after!=expected) { diagnose("inventory-changed"); return std::nullopt; }
    return scopeReport(state);
}

int output(const QJsonObject& value, int code) {
    const auto bytes=QJsonDocument(value).toJson(QJsonDocument::Compact);
    std::fwrite(bytes.constData(),1,static_cast<std::size_t>(bytes.size()),stdout);
    std::fputc('\n',stdout);
    return code;
}
int failure() {
    return output({{QStringLiteral("protocol"),1}, {QStringLiteral("state"),QStringLiteral("unconfirmed")},
                   {QStringLiteral("reason"),diagnostic.isEmpty()?QStringLiteral("unsupported-or-incomplete-scope"):diagnostic},
                   {QStringLiteral("native_domain"),nativeDomain},{QStringLiteral("native_code"),nativeCode}},5);
}
}

int main(int argc, char** argv) {
    QCoreApplication app(argc, argv);
    if (geteuid()==0) return failure();
    const auto args=app.arguments();
    const bool applying = args.size()==3 && args.at(1)==QStringLiteral("--apply-user-plan") && checksum(args.at(2));
    const bool systemApply=args.size()==3 && args.at(1)==QStringLiteral("--apply-system-plan") && checksum(args.at(2));
    if (args.size()!=1 && !applying && !systemApply) return failure();
    Error error;
    if (systemApply) {
        Object<FlatpakInstallation> target(flatpak_installation_new_system(nullptr,&error.value), &g_object_unref);
        if (!target || flatpak_installation_get_is_user(target.get()) ||
            string(flatpak_installation_get_id(target.get()))!=QStringLiteral("default")) return failure();
        const auto applied=preview(target.get(),args.at(2));
        if (!applied) return failure();
        return output({{QStringLiteral("protocol"),1},{QStringLiteral("state"),QStringLiteral("applied")},
                       {QStringLiteral("scope"),QStringLiteral("system:default")},
                       {QStringLiteral("id"),applied->value(QStringLiteral("id"))}},0);
    }
    Object<FlatpakInstallation> user(flatpak_installation_new_user(nullptr,&error.value), &g_object_unref);
    if (!user) { diagnose("user-installation",&error); return failure(); }
    if (applying) {
        const auto applied=preview(user.get(),args.at(2));
        if (!applied) return failure();
        return output({{QStringLiteral("protocol"),1},{QStringLiteral("state"),QStringLiteral("applied")},
                       {QStringLiteral("scope"),QStringLiteral("user")},
                       {QStringLiteral("id"),applied->value(QStringLiteral("id"))}},0);
    }
    Array system(flatpak_get_system_installations(nullptr,&error.value),&g_ptr_array_unref);
    if (!system) { diagnose("system-installations",&error); return failure(); }
    QMap<QString,QJsonObject> scopes;
    const auto personal=preview(user.get());
    if (!personal) return failure();
    scopes.insert(QStringLiteral("user"),*personal);
    for (guint i=0;i<system->len;++i) {
        const auto plan=preview(FLATPAK_INSTALLATION(g_ptr_array_index(system.get(),i)));
        if (!plan) return failure();
        const auto scope=plan->value(QStringLiteral("scope")).toString();
        if (scopes.contains(scope)) return failure();
        scopes.insert(scope,*plan);
    }
    if (!scopes.contains(QStringLiteral("system:default"))) {
        Error defaultError;
        Object<FlatpakInstallation> fallback(flatpak_installation_new_system(nullptr,&defaultError.value),&g_object_unref);
        if (!fallback) { diagnose("default-system-installation",&defaultError); return failure(); }
        const auto plan=preview(fallback.get());
        if (!plan || plan->value(QStringLiteral("scope")).toString()!=QStringLiteral("system:default")) return failure();
        scopes.insert(QStringLiteral("system:default"),*plan);
    }
    // A configured but unavailable additional installation must not be
    // mistaken for a confirmed empty scope.
    const QDir configDir(QStringLiteral("/etc/flatpak/installations.d"));
    const QRegularExpression section(QStringLiteral("^Installation \"([A-Za-z0-9_.-]{1,256})\"$"));
    for (const auto& file : configDir.entryInfoList({QStringLiteral("*.conf")}, QDir::Files)) {
        const auto path=file.absoluteFilePath().toUtf8();
        std::unique_ptr<GKeyFile,decltype(&g_key_file_unref)> keys(g_key_file_new(),&g_key_file_unref);
        if (!g_key_file_load_from_file(keys.get(),path.constData(),G_KEY_FILE_NONE,nullptr)) return failure();
        gsize count=0;
        std::unique_ptr<gchar*,decltype(&g_strfreev)> groups(g_key_file_get_groups(keys.get(),&count),&g_strfreev);
        if (!groups || count==0 || count>128) return failure();
        for (gsize i=0;i<count;++i) {
            const auto part=section.match(string(groups.get()[i]));
            if (!part.hasMatch() || !scopes.contains(QStringLiteral("system:")+part.captured(1))) return failure();
        }
    }
    QJsonArray results;
    bool attention=false;
    for (auto it=scopes.cbegin();it!=scopes.cend();++it) {
        results.append(it.value());
        attention=attention || it.value().value(QStringLiteral("needs_attention")).toBool();
    }
    return output({{QStringLiteral("protocol"),1},{QStringLiteral("state"),QStringLiteral("ready")},
                   {QStringLiteral("scopes"),results},{QStringLiteral("needs_attention"),attention}},0);
}
