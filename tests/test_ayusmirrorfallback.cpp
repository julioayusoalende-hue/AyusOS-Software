// SPDX-License-Identifier: GPL-3.0-or-later
#include "ayusmirrorfallback.hpp"
#include "ayuspartial.hpp"
#include <iostream>
#include <cstdlib>
using namespace ayusos;
#define CHECK(expression) do { if (!(expression)) { std::cerr << __LINE__ << ": " #expression "\n"; std::exit(1); } } while(false)

int main() {
    ConfigContract exact;
    exact.lines={{"cachyos-v3","Server","https://cdn77.cachyos.org/repo/x86_64_v3/cachyos-v3"},
                 {"ayusos","Server","https://example.invalid/repo"}};
    const auto mirrors=packageFallbacks(exact,"cachyos-v3");
    CHECK(mirrors.size()==2);
    CHECK(mirrors[0]=="https://download.cachyos.org/repo/x86_64_v3/cachyos-v3");
    CHECK(mirrors[1]=="https://mirror.cachyos.org/repo/x86_64_v3/cachyos-v3");
    CHECK(packageFallbacks(exact,"ayusos").empty());
    auto custom=exact;
    custom.lines.push_back({"cachyos-v3","Server","https://private.invalid/repo"});
    CHECK(packageFallbacks(custom,"cachyos-v3").empty());
    custom=exact;
    custom.lines.push_back({"cachyos-v3","CacheServer","https://private.invalid/cache"});
    CHECK(packageFallbacks(custom,"cachyos-v3").empty());
    custom=exact;
    custom.lines[0].value+="?token=private";
    CHECK(packageFallbacks(custom,"cachyos-v3").empty());
    custom.lines[0].value="https://cdn77.cachyos.org.evil/repo/x86_64_v3/cachyos-v3";
    CHECK(packageFallbacks(custom,"cachyos-v3").empty());
    custom.lines[0].value="https://cdn77.cachyos.org/repo/x86_64_v4/cachyos-v3";
    CHECK(packageFallbacks(custom,"cachyos-v3").empty());
    custom.lines[0].value="https://cdn77.cachyos.org/repo/x86_64_v3/cachyos-v3/";
    CHECK(packageFallbacks(custom,"cachyos-v3")==mirrors);

    CHECK(indexRetrievalError("error: failed retrieving file 'cachyos-v3.db' from private.example : 404\n"));
    CHECK(indexRetrievalError("failed retrieving file 'ayus-plan-lab.db.sig' from 127.0.0.1 : 404"));
    CHECK(!indexRetrievalError("error: invalid or corrupted database (PGP signature)"));
    CHECK(!indexRetrievalError("error: failed retrieving file 'package.pkg.tar.zst' from host"));
    CHECK(!indexRetrievalError("other error failed retrieving file 'repo.db' from host"));

    CHECK(rangeErrorFilename("failed retrieving file 'one-1-any.pkg.tar.zst' from example : The requested URL returned error: 416\n")=="one-1-any.pkg.tar.zst");
    CHECK(rangeErrorFilename("error: failed retrieving file 'one-1-any.pkg.tar.zst' from example : HTTP server doesn't seem to support byte ranges. Cannot resume.")=="one-1-any.pkg.tar.zst");
    CHECK(rangeErrorFilename("failed retrieving file 'one-1-any.pkg.tar.zst' from example : The requested URL returned error: 404").empty());
    CHECK(rangeErrorFilename("generic error: The requested URL returned error: 416").empty());
    CHECK(rangeErrorFilename("failed retrieving file 'one-1-any.pkg.tar.zst' from example : 416 extra").empty());
    CHECK(packageArchiveName("one-1-any.pkg.tar.zst"));
    CHECK(!packageArchiveName("../one-1-any.pkg.tar.zst"));
    CHECK(!packageArchiveName("one-1-any.pkg.tar.zst.sig"));
    CHECK(!packageArchiveName("one-1-any.pkg.tar.zst.part"));
    CHECK(!packageArchiveName("some.db"));
    struct stat partial{};
    partial.st_mode=S_IFREG|0644; partial.st_nlink=1; partial.st_size=100; partial.st_uid=0;
    CHECK(eligiblePartial(partial,42));
    partial.st_uid=42; CHECK(eligiblePartial(partial,42));
    partial.st_uid=43; CHECK(!eligiblePartial(partial,42)); partial.st_uid=0;
    partial.st_mode=S_IFLNK|0777; CHECK(!eligiblePartial(partial,42));
    partial.st_mode=S_IFREG|0666; CHECK(!eligiblePartial(partial,42));
    partial.st_mode=S_IFREG|0644; partial.st_nlink=2; CHECK(!eligiblePartial(partial,42));
    partial.st_nlink=1; partial.st_size=0; CHECK(!eligiblePartial(partial,42));
    RangePackage candidate{"one-1-any.pkg.tar.zst",true};
    CHECK(partialRecovery(candidate,nullptr,42)==PartialRecovery::Skip);
    candidate.initialUnsafe=true;
    CHECK(partialRecovery(candidate,nullptr,42)==PartialRecovery::Deny);
    candidate.initialUnsafe=false; candidate.initialSafe=true;
    candidate.initial.st_dev=1;candidate.initial.st_ino=10;
    CHECK(partialRecovery(candidate,nullptr,42)==PartialRecovery::AlreadyDiscarded);
    struct stat resumed{};
    resumed.st_dev=1;resumed.st_ino=10;resumed.st_mode=S_IFREG|0644;
    resumed.st_uid=0;resumed.st_nlink=1;resumed.st_size=100;
    CHECK(partialRecovery(candidate,&resumed,42)==PartialRecovery::Quarantine);
    resumed.st_ino=11;
    CHECK(partialRecovery(candidate,&resumed,42)==PartialRecovery::Deny);
    resumed.st_ino=10;resumed.st_mode=S_IFLNK|0777;
    CHECK(partialRecovery(candidate,&resumed,42)==PartialRecovery::Deny);
    CommitObservation recovered;
    recovered.retrieveStart(); recovered.logError(); recovered.retrieveDone(); recovered.mutationStart();
    CHECK(!recovered.incomplete(0,false));
    CHECK(recovered.incomplete(0,true));
    CHECK(!recovered.preTransactionFetchFailure(5,false,true));
    recovered.logError();
    CHECK(recovered.incomplete(0,false)); // PostTransaction hook errors fail closed.
    CommitObservation exhausted;
    exhausted.retrieveStart(); exhausted.logError(); exhausted.retrieveFailure();
    CHECK(exhausted.incomplete(5,false));
    CHECK(exhausted.preTransactionFetchFailure(5,false,true));
    CHECK(!exhausted.preTransactionFetchFailure(5,true,true));
    CHECK(exhausted.incomplete(0,false));
    CommitObservation unexplained;
    unexplained.logError();
    CHECK(unexplained.incomplete(0,false));
    CommitObservation preHook;
    preHook.mutationStart(); preHook.logError();
    CHECK(preHook.incomplete(0,false));
    CHECK(!preHook.preTransactionFetchFailure(5,false,true));
    std::cout << "AYUSOS_MIRROR_FALLBACK_AND_COMMIT_STATE_PASS\n";
}
