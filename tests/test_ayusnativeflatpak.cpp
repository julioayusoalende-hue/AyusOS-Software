// SPDX-License-Identifier: GPL-3.0-or-later
#include "ayusnativeflatpak.hpp"
#include <QJsonDocument>
#include <QJsonObject>
#include <iostream>
#include <cstdlib>
using namespace Qt::StringLiterals;
#define CHECK(expression) do { if (!(expression)) { std::cerr << __LINE__ << ": " #expression "\n"; std::exit(1); } } while(false)

int main() {
    const auto status=QJsonDocument::fromJson(R"({"state":"ready","groups":{"packages":[],"aur":[],"flatpak":["App Example"]}})").object().toVariantMap();
    const auto report=QJsonDocument::fromJson(R"({
        "doctor":{"state":"clear"},"cache":{"state":"clear"},"arch_news":{"state":"attention"},
        "repository_plan":{"state":"clear","additions":0,"removals":0},
        "flatpak_plan":{"state":"clear","operations":1,"scopes":[
            {"scope":"user","id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
             "needs_attention":false,"plan":[1,"user","state",[["user","app/org.example.App/x86_64/stable",
             "update","test","old","new","oldmeta","newmeta","oldperm","newperm","url",true,false,false,false]]]},
            {"scope":"system:default","id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
             "needs_attention":false,"plan":[1,"system:default","state",[]]}]}
        })").object().toVariantMap();
    const auto selected=ayusos::nativeFlatpakSelection(status,report);
    CHECK(!selected.isEmpty());
    CHECK(selected.value(u"names"_s).toStringList()==QStringList{u"org.example.App"_s});
    auto bad=status;
    auto groups=status.value(u"groups"_s).toMap();
    groups[u"aur"_s]=QVariantList{u"aur pending"_s};
    bad[u"groups"_s]=groups;
    CHECK(ayusos::nativeFlatpakSelection(bad,report).isEmpty());
    bad=status; groups=status.value(u"groups"_s).toMap();
    groups[u"packages"_s]=QVariantList{u"repo pending"_s};
    bad[u"groups"_s]=groups;
    CHECK(ayusos::nativeFlatpakSelection(bad,report).isEmpty());
    bad=status; bad[u"state"_s]=u"unconfirmed"_s;
    CHECK(ayusos::nativeFlatpakSelection(bad,report).isEmpty());
    auto altered=report;
    auto flat=report.value(u"flatpak_plan"_s).toMap();
    flat[u"state"_s]=u"attention"_s; altered[u"flatpak_plan"_s]=flat;
    CHECK(ayusos::nativeFlatpakSelection(status,altered).isEmpty());
    altered=report;
    auto repo=report.value(u"repository_plan"_s).toMap();
    repo[u"additions"_s]=1; altered[u"repository_plan"_s]=repo;
    CHECK(ayusos::nativeFlatpakSelection(status,altered).isEmpty());
    altered=report; flat=report.value(u"flatpak_plan"_s).toMap();
    auto scopes=flat.value(u"scopes"_s).toList(); scopes.removeLast(); flat[u"scopes"_s]=scopes; altered[u"flatpak_plan"_s]=flat;
    CHECK(ayusos::nativeFlatpakSelection(status,altered).isEmpty());
    std::cout << "AYUSOS_NATIVE_FLATPAK_SELECTION_PASS\n";
}
