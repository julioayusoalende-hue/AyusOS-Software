// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "ayusconfigcontract.hpp"

namespace ayusos {
// The actual failure involved a single, known vendor CDN. Never infer mirror
// URLs from custom domains or add servers to custom/private repositories.
// The GEO mirror and canonical vendor mirror are documented in CachyOS's
// official mirror list. The latter is a last-resort package source only.
// No configuration edits: the caller appends these to its private ALPM
// handle *after* verifying the approved package plan and before commit.
inline std::vector<std::string> packageFallbacks(const ConfigContract& config,
                                                 const std::string& repo) {
    std::string arch;
    if (repo == "cachyos") arch = "x86_64";
    else {
        for (const auto& tier: {"v3", "v4"})
            if (repo == std::string("cachyos-")+tier ||
                repo == std::string("cachyos-core-")+tier ||
                repo == std::string("cachyos-extra-")+tier)
                arch=std::string("x86_64_")+tier;
    }
    if (arch.empty()) return {};
    const std::string path="/repo/"+arch+"/"+repo;
    const std::string cdn="https://cdn77.cachyos.org"+path;
    std::vector<std::string> servers;
    for (const auto& line:config.lines) {
        if (line.section!=repo) continue;
        if (line.key=="CacheServer") return {}; // Respect explicit cache configuration.
        if (line.key=="Server") servers.push_back(line.value);
    }
    // Do not change already-ranked lists, even other official mirrors.
    if (servers.size()!=1 || (servers[0]!=cdn && servers[0]!=cdn+"/")) return {};
    return {"https://download.cachyos.org"+path,"https://mirror.cachyos.org"+path};
}

struct CommitObservation {
    bool retrieving=false, retrieved=false, retrieveFailed=false;
    bool started=false, downloadError=false, otherError=false;
    void retrieveStart() { retrieving=true; retrieved=false; }
    void retrieveDone() { retrieving=false; retrieved=true; }
    void retrieveFailure() { retrieving=false; retrieveFailed=true; }
    void mutationStart() { started=true; retrieving=false; }
    void logError() {
        if (retrieving && !started) downloadError=true;
        else otherError=true;
    }
    bool incomplete(int rc,bool asked) const {
        return rc!=0 || asked || otherError || retrieveFailed || (downloadError && !retrieved);
    }
    bool preTransactionFetchFailure(int rc,bool asked,bool retrieveErrno) const {
        return rc!=0 && !asked && !started && (retrieveFailed || retrieveErrno);
    }
};
}
