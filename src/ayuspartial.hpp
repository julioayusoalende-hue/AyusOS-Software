// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <cerrno>
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>
#include <fcntl.h>
#include <linux/fs.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

namespace ayusos {
inline bool packageArchiveName(std::string_view name) noexcept {
    return name.size()<=240 && name.size()>12 && !name.starts_with(".") &&
        name.find_first_not_of("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789@._+~:-")==std::string_view::npos &&
        (name.ends_with(".pkg.tar.zst") || name.ends_with(".pkg.tar.xz") ||
         name.ends_with(".pkg.tar.gz") || name.ends_with(".pkg.tar"));
}
struct RangePackage {
    std::string filename;
    bool rangeFailure=false;
    bool initialSafe=false;
    bool initialUnsafe=false;
    struct stat initial{};
};
class ScopedFd {
    int fd_=-1;
public:
    explicit ScopedFd(int fd=-1):fd_(fd){}
    ~ScopedFd(){ if(fd_>=0) close(fd_); }
    ScopedFd(const ScopedFd&)=delete;
    ScopedFd& operator=(const ScopedFd&)=delete;
    int get() const{return fd_;}
    void reset(int fd){if(fd_>=0) close(fd_);fd_=fd;}
};
inline bool rootDirectory(int fd, bool privateDir=false) noexcept {
    struct stat st{};
    return fd>=0 && fstat(fd,&st)==0 && S_ISDIR(st.st_mode) && st.st_uid==0 &&
        !(st.st_mode & (privateDir ? 0077 : 0022));
}
inline int secureCacheDirectory() {
    ScopedFd parent(open("/",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC));
    if(!rootDirectory(parent.get())) return -1;
    for(const char* item:{"var","cache","pacman","pkg"}) {
        int child=openat(parent.get(),item,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        if(!rootDirectory(child)){if(child>=0)close(child);return -1;}
        parent.reset(child);
    }
    return fcntl(parent.get(),F_DUPFD_CLOEXEC,0);
}
inline bool eligiblePartial(const struct stat& st,uid_t downloadUser) noexcept {
    return S_ISREG(st.st_mode) && st.st_nlink==1 && st.st_size>0 &&
        (st.st_uid==0 || st.st_uid==downloadUser) && !(st.st_mode & (0022|07000));
}
inline bool sameInode(const struct stat& a,const struct stat& b) noexcept {
    return a.st_dev==b.st_dev && a.st_ino==b.st_ino && a.st_mode==b.st_mode &&
        a.st_uid==b.st_uid && a.st_nlink==b.st_nlink && a.st_size==b.st_size &&
        a.st_ctim.tv_sec==b.st_ctim.tv_sec && a.st_ctim.tv_nsec==b.st_ctim.tv_nsec;
}
// Record the known, exact pre-transaction partials before ALPM may move or
// discard them. Do not edit the cache here.
inline bool snapshotPartials(std::vector<RangePackage>& packages,uid_t owner,struct stat& cacheIdentity) {
    ScopedFd cache(secureCacheDirectory());
    if(cache.get()<0 || fstat(cache.get(),&cacheIdentity)!=0)return false;
    for(auto& pkg:packages) {
        if(!packageArchiveName(pkg.filename)){pkg.initialUnsafe=true;continue;}
        const auto part=pkg.filename+".part";
        struct stat st{}, full{};
        if(fstatat(cache.get(),pkg.filename.c_str(),&full,AT_SYMLINK_NOFOLLOW)==0) continue;
        if(errno!=ENOENT){pkg.initialUnsafe=true;continue;}
        if(fstatat(cache.get(),part.c_str(),&st,AT_SYMLINK_NOFOLLOW)!=0){
            if(errno!=ENOENT)pkg.initialUnsafe=true;
            continue;
        }
        if(!eligiblePartial(st,owner)){pkg.initialUnsafe=true;continue;}
        pkg.initialSafe=true;
        pkg.initial=st;
    }
    return true;
}
inline bool sameObject(const struct stat& a,const struct stat& b) noexcept {
    return a.st_dev==b.st_dev && a.st_ino==b.st_ino;
}
enum class PartialRecovery { Skip, AlreadyDiscarded, Quarantine, Deny };
// Also used by the bounded unit fixture. The caller has already checked
// the cache path, and a failed stat error other than ENOENT is denied.
inline PartialRecovery partialRecovery(const RangePackage& pkg,const struct stat* current,uid_t owner) noexcept {
    if(!pkg.rangeFailure)return PartialRecovery::Skip;
    if(pkg.initialUnsafe || !packageArchiveName(pkg.filename))return PartialRecovery::Deny;
    if(!pkg.initialSafe)return PartialRecovery::Skip;
    if(!current)return PartialRecovery::AlreadyDiscarded;
    if(!eligiblePartial(*current,owner) || !sameObject(pkg.initial,*current))return PartialRecovery::Deny;
    return PartialRecovery::Quarantine;
}
 // Created only inside ALPM's held transaction lock, after a failed retrieval
// and before any hook or package operation. A failed retry leaves the old
// partial in a root-only directory for recovery; no completed archive is touched.
class PartialQuarantine {
    struct Entry { std::string name; struct stat snapshot; bool moved=false; };
    ScopedFd cache,folder;
    std::string dirname;
    std::vector<Entry> entries;
public:
    bool moveAffected(const std::vector<RangePackage>& packages,uid_t downloadUser,const struct stat& cacheIdentity) {
        cache.reset(secureCacheDirectory());
        struct stat currentCache{};
        if(cache.get()<0 || fstat(cache.get(),&currentCache)!=0 || !sameObject(cacheIdentity,currentCache)) return false;
        bool disappeared=false;
        // Bound both the number of affected paths and retained partial data.
        std::uint64_t total=0;
        for(const auto& pkg:packages) {
            if(!pkg.rangeFailure) continue;
            if(!packageArchiveName(pkg.filename) || pkg.initialUnsafe) return false;
            // No safe predownload partial: never infer a recovery from a
            // generic 416 on a fresh transfer.
            if(!pkg.initialSafe) continue;
            const auto part=pkg.filename+".part";
            // Completed archives, signatures, unrelated files and other caches
            // are outside this operation. If ALPM removed the failed part
            // already, the observed predownload partial is gone and the next
            // revalidated attempt is necessarily fresh. Pacman 7.1 sets
            // unlink_on_fail on exhausted HTTP errors; do not require a file
            // which libalpm has already discarded.
            struct stat st{}, full{};
            if(fstatat(cache.get(),pkg.filename.c_str(),&full,AT_SYMLINK_NOFOLLOW)==0) continue;
            if(errno!=ENOENT) return false;
            if(fstatat(cache.get(),part.c_str(),&st,AT_SYMLINK_NOFOLLOW)!=0){
                if(errno==ENOENT){
                    if(partialRecovery(pkg,nullptr,downloadUser)==PartialRecovery::AlreadyDiscarded)disappeared=true;
                    continue;
                }
                return false;
            }
            if(partialRecovery(pkg,&st,downloadUser)!=PartialRecovery::Quarantine) return false;
            if(entries.size()>=32 || static_cast<std::uint64_t>(st.st_size)>8ULL*1024*1024*1024-total) return false;
            total+=static_cast<std::uint64_t>(st.st_size);
            entries.push_back({part,st,false});
        }
        if(entries.empty())return disappeared;
        dirname=".ayusos-range-"+std::to_string(getpid());
        // Never reuse a previous quarantine, even if a PID has been recycled.
        if(mkdirat(cache.get(),dirname.c_str(),0700)!=0)return false;
        folder.reset(openat(cache.get(),dirname.c_str(),O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC));
        if(!rootDirectory(folder.get(),true))return false;
        for(auto& entry:entries) {
            struct stat current{};
            if(fstatat(cache.get(),entry.name.c_str(),&current,AT_SYMLINK_NOFOLLOW)!=0 ||
                !sameInode(entry.snapshot,current))return false;
            if(syscall(SYS_renameat2,cache.get(),entry.name.c_str(),folder.get(),entry.name.c_str(),RENAME_NOREPLACE)!=0)
                return false;
            entry.moved=true;
        }
        return true;
    }
    // Only the exact quarantined inodes from THIS attempt may be removed,
    // and only after the new signed transaction was verified as applied.
    void cleanupSuccess() noexcept {
        if(folder.get()<0)return;
        for(const auto& e:entries) {
            if(!e.moved)continue;
            struct stat st{};
            if(fstatat(folder.get(),e.name.c_str(),&st,AT_SYMLINK_NOFOLLOW)==0 &&
                S_ISREG(st.st_mode) && st.st_dev==e.snapshot.st_dev && st.st_ino==e.snapshot.st_ino && st.st_nlink==1)
                unlinkat(folder.get(),e.name.c_str(),0);
        }
        struct stat own{}, current{};
        if(fstat(folder.get(),&own)==0 && fstatat(cache.get(),dirname.c_str(),&current,AT_SYMLINK_NOFOLLOW)==0 &&
            own.st_dev==current.st_dev && own.st_ino==current.st_ino)
            unlinkat(cache.get(),dirname.c_str(),AT_REMOVEDIR);
    }
};
}
