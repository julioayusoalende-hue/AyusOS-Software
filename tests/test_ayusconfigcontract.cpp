// SPDX-License-Identifier: GPL-3.0-or-later
#include "ayusconfigcontract.hpp"
#include <iostream>
#include <cstdlib>

using namespace ayusos;
#define CHECK(expression) do { if (!(expression)) { std::cerr << __LINE__ << ": " #expression "\n"; std::exit(1); } } while(false)

int main() {
    const std::string base="[options]\nRootDir = /\nDBPath = /var/lib/pacman/\nCacheDir = /var/cache/pacman/pkg/\n"
      "HookDir = /etc/pacman.d/hooks/\nHoldPkg = pacman\nHoldPkg = glibc\nArchitecture = x86_64\n"
      "NoExtract = usr/share/wallpapers/example/*\nParallelDownloads = 10\nDownloadUser = alpm\n"
      "SigLevel = Required DatabaseOptional\nCheckSpace\nDisableDownloadTimeout\n"
      "[core]\nServer = https://example.invalid/core/os/x86_64\nServer = https://second.invalid/core/os/x86_64\n";
    auto ok=inspectResolvedConfig(base);
    CHECK(ok && ok->manualReasons.empty());
    CHECK(std::ranges::count_if(ok->lines,[](const auto& l){return l.key=="Server";})==2);
    CHECK(std::ranges::count_if(ok->lines,[](const auto& l){return l.key=="HoldPkg";})==2);
    CHECK(std::ranges::any_of(ok->lines,[](const auto& l){return l.key=="NoExtract" && l.value=="usr/share/wallpapers/example/*";}));
    auto unknown=inspectResolvedConfig(base+"NewFlag = something\n");
    CHECK(unknown && !unknown->manualReasons.empty());
    auto weak=inspectResolvedConfig(base+"SigLevel = Optional TrustAll\n");
    CHECK(weak && !weak->manualReasons.empty());
    auto mixed=inspectResolvedConfig(base+"SigLevel = PackageOptional DatabaseOptional\n");
    CHECK(mixed && !mixed->manualReasons.empty());
    auto bad=inspectResolvedConfig("[options]\nRootDir = /mnt\nXferCommand = /usr/bin/test\n[core]\nServer = https://example.invalid/\n");
    CHECK(bad && bad->manualReasons.size()==2);
    CHECK(!inspectResolvedConfig("[core]\nServer = https://example.invalid\n[options]\nRootDir = /\n"));
    CHECK(!inspectResolvedConfig(base+"[core]\nServer = test\n"));
    CHECK(!inspectResolvedConfig("[options]\n"));
    CHECK(!inspectResolvedConfig(std::string("abc\0def",7)));
    std::cout << "AYUSOS_FULL_PACMAN_CONFIG_CONTRACT_PASS\n";
}
