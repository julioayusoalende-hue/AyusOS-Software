// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "ayusconfigcontract.hpp"
#include <string_view>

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

// C-locale Pacman/libalpm retrieval diagnostic, not a generic sync error.
// Never retain or present the source URL. Only use this as a UI/phase hint,
// never as permission to edit configuration or weaken signature checks.
inline bool indexRetrievalError(std::string_view text) noexcept {
    constexpr std::string_view prefix="failed retrieving file '";
    while (!text.empty()) {
        const auto newline=text.find('\n');
        auto line=text.substr(0,newline);
        if (line.starts_with("error: ")) line.remove_prefix(7);
        if (line.starts_with(prefix)) {
            line.remove_prefix(prefix.size());
            const auto end=line.find("' from ");
            if (end!=std::string_view::npos) {
                auto name=line.substr(0,end);
                if (name.ends_with(".sig")) name.remove_suffix(4);
                if (name.ends_with(".db")) {
                    name.remove_suffix(3);
                    if (!name.empty() && name.size()<=128 &&
                        name.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_+")==std::string_view::npos)
                        return true;
                }
            }
        }
        if (newline==std::string_view::npos) break;
        text.remove_prefix(newline+1);
    }
    return false;
}

// Match only fixed libalpm retrieval diagnostics, never emit URLs or arbitrary names.
inline std::string_view rangeErrorFilename(std::string_view text) noexcept {
    constexpr std::string_view prefix="failed retrieving file '";
    if (text.starts_with("error: ")) text.remove_prefix(7);
    if (!text.starts_with(prefix)) return {};
    text.remove_prefix(prefix.size());
    const auto end=text.find("' from ");
    if (end==std::string_view::npos) return {};
    const auto result=text.substr(0,end);
    auto tail=text.substr(end+7);
    const auto sep=tail.rfind(" : ");
    if (sep==std::string_view::npos) return {};
    tail.remove_prefix(sep+3);
    if (tail.ends_with("\n")) tail.remove_suffix(1);
    if (tail=="The requested URL returned error: 416" ||
        tail=="HTTP server doesn't seem to support byte ranges. Cannot resume." ||
        tail=="HTTP server does not seem to support byte ranges. Cannot resume." ||
        tail=="Requested range was not delivered by the server") return result;
    return {};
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
