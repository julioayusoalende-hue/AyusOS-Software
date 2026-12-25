// SPDX-License-Identifier: GPL-3.0-or-later
// Fixed-purpose Polkit child. Never take a config path, package name, flags,
// repository URL or executable from the caller.
#include "ayusconfigcontract.hpp"
#include "ayusplan.hpp"
#include "pi/update_notice.hpp"
#include <QCoreApplication>
#include <QFile>
#include <QProcess>
#include <QProcessEnvironment>
#include <charconv>
#include <csignal>
#include <cstdio>
#include <sys/stat.h>
#include <unistd.h>

using namespace Qt::StringLiterals;
namespace {
QByteArray query(const QString& file, const QStringList& args = {}) {
    QProcess p;
    p.setStandardInputFile(QProcess::nullDevice());
    p.start(file, args);
    if (!p.waitForStarted(5000) || !p.waitForFinished(90000) ||
        p.exitStatus()!=QProcess::NormalExit || p.exitCode()!=0 ||
        !p.readAllStandardError().trimmed().isEmpty()) return {};
    const auto bytes=p.readAllStandardOutput();
    return bytes.size()<=8*1024*1024 ? bytes : QByteArray{};
}

bool notices(const pi::pacman_conf::Config& cfg, const QString& news) {
    if (query(u"/usr/bin/python3"_s,{u"-I"_s,u"/usr/lib/ayusos/software-preflight.py"_s,
          u"--verify-news"_s,news}).trimmed()!="verified") return false;
    if (!pi::update_notice::applies(cfg.repos)) return true;
    const auto response=query(u"/usr/bin/curl"_s,{u"-q"_s,u"-sS"_s,u"--proto"_s,u"=https"_s,
        u"--max-time"_s,u"15"_s,u"--max-filesize"_s,u"65536"_s,u"-w"_s,u"%{response_code}"_s,
        u"https://iso-stats.cachyos.org/api/v2/last_update_notice"_s});
    const auto code=response.right(3);
    if (code!="200" && code!="404") return false;
    const auto message=pi::update_notice::read(code=="404", response.chopped(3).toStdString());
    if (!message) return false;
    QFile seen(QString::fromStdString(cfg.db_path)+u"/local/CACHY_UPDATE_NOTICE"_s);
    return message->id.empty() || (seen.open(QIODevice::ReadOnly) &&
        !pi::update_notice::pending(*message,seen.read(4096).toStdString()));
}

bool configure(alpm_handle_t* h, const ayusos::ConfigContract& contract) {
    // Handle::open already applied the db, architectures, ignore lists,
    // AssumeInstalled, CacheDir, GPGDir, SigLevel and Usage in config order.
    std::map<std::string,alpm_db_t*> repos;
    for (auto* n=alpm_get_syncdbs(h); n; n=n->next) {
        auto* db=static_cast<alpm_db_t*>(n->data);
        const int level=alpm_db_get_siglevel(db);
        if (level<0 || !(level & ALPM_SIG_PACKAGE) ||
            (level & (ALPM_SIG_PACKAGE_OPTIONAL|ALPM_SIG_PACKAGE_MARGINAL_OK|ALPM_SIG_PACKAGE_UNKNOWN_OK))) return false;
        repos.emplace(alpm_db_get_name(db),db);
    }
    bool log=false;
    for (const auto& [section,key,value]:contract.lines) {
        const char* arg=value.c_str();
        int rc=0;
        if (section!="options") {
            const auto db=repos.find(section);
            if (db==repos.end()) return false;
            if (key=="Server") rc=alpm_db_add_server(db->second,arg);
            else if (key=="CacheServer") rc=alpm_db_add_cache_server(db->second,arg);
        } else if (key=="HookDir") rc=alpm_option_add_hookdir(h,arg);
        else if (key=="LogFile") { rc=alpm_option_set_logfile(h,arg); log=true; }
        else if (key=="DownloadUser") rc=alpm_option_set_sandboxuser(h,arg);
        else if (key=="NoUpgrade") rc=alpm_option_add_noupgrade(h,arg);
        else if (key=="NoExtract") rc=alpm_option_add_noextract(h,arg);
        else if (key=="CheckSpace") rc=alpm_option_set_checkspace(h,1);
        else if (key=="UseSyslog") rc=alpm_option_set_usesyslog(h,1);
        else if (key=="DisableDownloadTimeout") rc=alpm_option_set_disable_dl_timeout(h,1);
        else if (key=="DisableSandbox") return false;
        else if (key=="DisableSandboxNetwork") {
#ifdef AYUS_NETWORK_FLAG
            rc=alpm_option_set_disable_sandbox_network(h,1);
#else
            return false;
#endif
        } else if (key=="DisableSandboxFilesystem" || key=="DisableSandboxSyscalls") {
#ifdef AYUS_SPLIT_SANDBOX
            rc=key=="DisableSandboxFilesystem" ? alpm_option_set_disable_sandbox_filesystem(h,1)
                                               : alpm_option_set_disable_sandbox_syscalls(h,1);
#else
            return false;
#endif
        } else if (key=="ParallelDownloads") {
            unsigned int num=0;
            const auto end=arg+value.size();
            auto result=std::from_chars(arg,end,num);
            if (result.ec!=std::errc{} || result.ptr!=end || num==0) return false;
            rc=alpm_option_set_parallel_downloads(h,num);
        }
        if (rc!=0) return false;
    }
    // LocalFileSigLevel and RemoteFileSigLevel do not govern sync upgrades.
    return log && !repos.empty();
}

void reject(void* ctx,alpm_question_t* q) noexcept {
    // No question is part of ordinary consent. Provider 0 means select the
    // first provider, so veto the entire prepared operation as well.
    *static_cast<bool*>(ctx)=true;
    // For SELECT_PROVIDER zero means the first candidate, never consent.
    // All questions invalidate the prepared transaction whatever the response.
    q->any.answer=0;
    if (q->type==ALPM_QUESTION_SELECT_PROVIDER) q->select_provider.use_index=-1;
    std::fprintf(stderr,"libalpm question rejected: %u\n",static_cast<unsigned>(q->type));
}

void captureError(void* ctx, alpm_loglevel_t level, const char*, va_list) noexcept {
    if ((level & ALPM_LOG_ERROR)!=0) *static_cast<bool*>(ctx)=true;
}

struct TransactionLock {
    alpm_handle_t* h;
    ~TransactionLock() { alpm_trans_release(h); }
};

int fail(const char* reason) {
    std::fprintf(stderr,"AyusOS: %s\n",reason);
    return 5;
}
}

namespace pi::alpm {
struct LockedUpgrade {
    static int run(const QString& id,const QString& news) {
        const auto raw=query(u"/usr/bin/pacman-conf"_s);
        auto contract=ayusos::inspectResolvedConfig(raw.toStdString());
        if (!contract || !contract->manualReasons.empty()) return fail("config");
        const auto cfg=pacman_conf::parse(raw.toStdString());
        if (cfg.root_dir!="/" || cfg.db_path!="/var/lib/pacman/" || cfg.cache_dirs.empty())
            return fail("nonstandard database");
        if (query(u"/usr/lib/ayusos-control-center/doctor.py"_s,{u"check"_s}).trimmed().isEmpty())
            return fail("doctor");
        if (!notices(cfg,news)) return fail("notices");
        const auto identity=ayusos::configIdentity(raw,cfg.gpg_dir);
        if (identity.isEmpty()) return fail("keyring");
        bool asked=false;
        // A rejected signature may leave no local sync database. Only this
        // refresh path validates after download, before any transaction.
        auto owner=Handle::openImpl(cfg,true);
        if (!owner) return fail("open");
        auto* h=owner->m_raw.get();
        if (!configure(h,*contract) || alpm_option_set_questioncb(h,reject,&asked)!=0)
            return fail("policy");
        if (alpm_db_update(h,alpm_get_syncdbs(h),0)<0 || asked) return fail("refresh");
        for (auto* n=alpm_get_syncdbs(h); n; n=n->next) {
            if (alpm_db_get_valid(static_cast<alpm_db_t*>(n->data))!=0 || asked)
                return fail("invalid database");
        }
        if (alpm_trans_init(h,0)!=0) return fail("lock");
        const TransactionLock lock{h};
        alpm_list_t* details=nullptr;
        if (alpm_sync_sysupgrade(h,0)!=0 || asked || alpm_trans_prepare(h,&details)!=0 ||
            asked || alpm_trans_get_remove(h)) return fail("special transaction");
        Plan plan;
        for (auto* n=alpm_trans_get_add(h); n; n=n->next) {
            auto* p=static_cast<alpm_pkg_t*>(n->data);
            const auto* name=alpm_pkg_get_name(p);
            auto* prev=alpm_db_get_pkg(alpm_get_localdb(h),name);
            auto* db=alpm_pkg_get_db(p);
            if (!db || !alpm_pkg_get_arch(p) || !alpm_pkg_get_sha256sum(p)) return fail("metadata");
            auto& row=plan.add.emplace_back(name,alpm_pkg_get_version(p),false,prev!=nullptr);
            row.repository=alpm_db_get_name(db);
            row.architecture=alpm_pkg_get_arch(p);
            row.sha256=alpm_pkg_get_sha256sum(p);
            if (prev) row.previous_version=alpm_pkg_get_version(prev);
        }
        const auto local=query(u"/usr/bin/pacman"_s,{u"-Q"_s});
        const auto exact=ayusos::exactPlan(plan,identity,ayusos::sha256(local));
        if (plan.add.empty() || local.isEmpty() || !exact || exact->value(u"id"_s).toString()!=id ||
            !notices(cfg,news) || identity!=ayusos::configIdentity(raw,cfg.gpg_dir) || raw!=query(u"/usr/bin/pacman-conf"_s) || asked)
            return fail("proposal changed");
        alpm_logaction(h,"AyusOS","approved %s\n",id.toLatin1().constData());
        // Pacman may return success even when a post-transaction hook
        // failed. Packages may already be installed. Do not retry automatically.
        bool loggedError=false;
        if (alpm_option_set_logcb(h,captureError,&loggedError)!=0) return fail("logging");
        const int committed=alpm_trans_commit(h,&details);
        alpm_option_set_logcb(h,nullptr,nullptr);
        if (committed!=0 || asked || loggedError) return fail("commit or hook incomplete");
        const auto after=query(u"/usr/bin/pacman"_s,{u"-Q"_s}).split('\n');
        for (const auto& row:plan.add)
            if (!after.contains(QByteArray::fromStdString(row.name+" "+row.version))) return fail("verify");
        return 0;
    }
};
}

int main(int argc,char** argv) {
    if (geteuid()!=0 || argc!=3 || chdir("/")!=0 || clearenv()!=0) return 5;
    setenv("PATH","/usr/bin",1);
    setenv("LC_ALL","C",1);
    setenv("HOME","/root",1);
    umask(0022);
    QCoreApplication app(argc,argv);
    const auto args=app.arguments();
    if (args.size()!=3 || !ayusos::validDigest(args.at(1)) || !ayusos::validDigest(args.at(2))) return 5;
    for (int sig:{SIGTERM,SIGINT,SIGHUP,SIGPIPE}) std::signal(sig, [](int){});
    const int rc=pi::alpm::LockedUpgrade::run(args.at(1),args.at(2));
    if (rc==0) std::printf("{\"protocol\":1,\"state\":\"applied\",\"id\":\"%s\"}\n",args.at(1).toLatin1().constData());
    return rc;
}
