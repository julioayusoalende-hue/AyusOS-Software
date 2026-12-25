// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <algorithm>
#include <array>
#include <cctype>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <string_view>
#include <vector>

namespace ayusos {
// Full resolved pacman-conf contract for a future privileged runner.
// Never reuse the read-only preview's narrower configuration for execution.
// Preserve repeated directives and ordering; unknown fields prevent the
// native path instead of silently ignoring user/admin configuration.
struct ConfigLine {
    std::string section;
    std::string key;
    std::string value;
    bool operator==(const ConfigLine&) const = default;
};
struct ConfigContract {
    std::vector<ConfigLine> lines;
    std::vector<std::string> manualReasons;
};

inline std::string_view trimConfig(std::string_view value) {
    auto whitespace=[](char c){ return c==' ' || c=='\t' || c=='\r'; };
    while (!value.empty() && whitespace(value.front())) value.remove_prefix(1);
    while (!value.empty() && whitespace(value.back())) value.remove_suffix(1);
    return value;
}
inline bool configToken(std::string_view token) {
    return !token.empty() && token.size()<=128 && std::ranges::all_of(token,[](char c) {
        return std::isalnum(static_cast<unsigned char>(c)) || c=='.' || c=='_' || c=='-';
    });
}

inline std::optional<ConfigContract> inspectResolvedConfig(std::string_view text) {
    using namespace std::string_view_literals;
    if (text.empty() || text.size()>1024*1024 || text.find('\0')!=std::string_view::npos) return std::nullopt;
    constexpr std::array requiredValues{
        "RootDir"sv,"DBPath"sv,"CacheDir"sv,"HookDir"sv,"GPGDir"sv,"LogFile"sv,
        "Architecture"sv,"HoldPkg"sv,"IgnorePkg"sv,"IgnoreGroup"sv,"NoExtract"sv,"NoUpgrade"sv,
        "AssumeInstalled"sv,"ParallelDownloads"sv,"DownloadUser"sv,"SigLevel"sv,
        "LocalFileSigLevel"sv,"RemoteFileSigLevel"sv,"CleanMethod"sv,"XferCommand"sv};
    constexpr std::array flags{"CheckSpace"sv,"UseSyslog"sv,"Color"sv,"ILoveCandy"sv,"VerbosePkgLists"sv,
        "DisableDownloadTimeout"sv,"DisableSandbox"sv,"DisableSandboxFilesystem"sv,"DisableSandboxSyscalls"sv,"DisableSandboxNetwork"sv,
        "TotalDownload"sv,"NoProgressBar"sv};
    constexpr std::array repoFields{"Server"sv,"CacheServer"sv,"Usage"sv,"SigLevel"sv};

    ConfigContract result;
    std::set<std::string> sections;
    std::string section;
    while (!text.empty()) {
        const auto end=text.find('\n');
        auto line=trimConfig(text.substr(0,end));
        text=end==std::string_view::npos ? std::string_view{} : text.substr(end+1);
        if (line.empty() || line.front()=='#') continue;
        if (line.front()=='[') {
            if (line.size()<3 || line.back()!=']') return std::nullopt;
            const auto inner=trimConfig(line.substr(1,line.size()-2));
            if (!configToken(inner)) return std::nullopt;
            section=std::string(inner);
            if ((sections.empty() && section!="options") || !sections.insert(section).second) return std::nullopt;
            continue;
        }
        if (section.empty() || result.lines.size()>=20000) return std::nullopt;
        const auto equal=line.find('=');
        const auto key=trimConfig(line.substr(0,equal));
        const auto value=equal==std::string_view::npos ? std::string_view{} : trimConfig(line.substr(equal+1));
        if (!configToken(key) || value.size()>16384 ||
            std::ranges::any_of(value,[](char c){auto v=static_cast<unsigned char>(c);return (v<32 && c!='\t')||v==127;}))
            return std::nullopt;
        result.lines.push_back({section,std::string(key),std::string(value)});
        const bool opts=section=="options";
        const bool knownFlag=opts && std::ranges::find(flags,key)!=flags.end();
        const bool knownField=opts ? std::ranges::find(requiredValues,key)!=requiredValues.end()
                                   : std::ranges::find(repoFields,key)!=repoFields.end();
        if (!knownFlag && !knownField)
            result.manualReasons.push_back("Unknown directive ["+section+"] "+std::string(key));
        else if (knownField && value.empty())
            result.manualReasons.push_back("Missing value ["+section+"] "+std::string(key));
        else if (knownFlag && !value.empty() && value!="1")
            result.manualReasons.push_back("Unsupported flag value ["+section+"] "+std::string(key));
        if (opts && key=="RootDir" && value!="/")
            result.manualReasons.emplace_back("Non-default root directory requires separate handling.");
        if (opts && key=="XferCommand")
            result.manualReasons.emplace_back("Custom download command needs separate validation.");
        // Do not change signature policies. A future executor must verify the
        // installed configuration and must explicitly handle weaker policies.
        if (key=="SigLevel") {
            auto words=value;
            while (!words.empty()) {
                const auto end=words.find_first_of(" \t");
                const auto word=words.substr(0,end);
                if (word=="Never"sv || word=="PackageNever"sv || word=="DatabaseNever"sv ||
                    word=="TrustAll"sv || word=="PackageTrustAll"sv || word=="DatabaseTrustAll"sv ||
                    word=="Optional"sv || word=="PackageOptional"sv) {
                    result.manualReasons.push_back("Package or repository signature policy needs verification in ["+section+"]");
                    break;
                }
                words=end==std::string_view::npos ? std::string_view{} : trimConfig(words.substr(end+1));
            }
        }
    }
    if (!sections.contains("options") || sections.size()<2 || result.lines.empty()) return std::nullopt;
    return result;
}
}
