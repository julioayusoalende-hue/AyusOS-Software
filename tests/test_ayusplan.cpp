// SPDX-License-Identifier: GPL-3.0-or-later
#include "ayusplan.hpp"
#include <iostream>
#include <cstdlib>

using namespace ayusos;
#define CHECK(expression) do { if (!(expression)) { std::cerr << __LINE__ << ": " #expression "\n"; std::exit(1); } } while (false)

int main() {
    CHECK(validLocalInventory("pkg-a 1:2.0+r10-1\npkg-b 3.2-1\n"));
    CHECK(validLocalInventory("pkg-a 1%2-1\n"));
    CHECK(!validLocalInventory(""));
    CHECK(!validLocalInventory("pkg-a 1-1"));
    CHECK(!validLocalInventory("pkg-a 1-1\npkg-a 2-1\n"));
    CHECK(!validLocalInventory("warning: database file\n"));
    CHECK(!validLocalInventory("pkg-a 1-1\n\n"));
    CHECK(!validLocalInventory("pkg-a 1\t2\n"));
    CHECK(!validLocalInventory("pkg-a  2-1\n"));
    const auto args=localInventoryArguments(QStringLiteral("/srv/custom db/"));
    CHECK(args.size()==9 && args[1]==QStringLiteral("/dev/null") &&
          args[5]==QStringLiteral("/srv/custom db/") && args.last()==QStringLiteral("-Q"));
    const auto conf = sha256("config");
    const auto installed = sha256("versions");
    pi::alpm::Plan plan;
    plan.add = {
        {"pkg-a","2-1",false,true,"core","any",std::string(64,'a'),"1-1"},
        {"pkg-b","3-1",false,false,"extra","x86_64",std::string(64,'b'),""}
    };
    const auto baseline = exactPlan(plan,conf,installed);
    CHECK(baseline);
    CHECK(!baseline->value(QStringLiteral("needs_attention")).toBool());
    const auto id = baseline->value(QStringLiteral("id"));
    auto different = [&](const pi::alpm::Plan& altered) {
        const auto result = exactPlan(altered,conf,installed);
        return result && result->value(QStringLiteral("id")) != id;
    };
    auto changed = plan;
    std::ranges::reverse(changed.add);
    CHECK(exactPlan(changed,conf,installed)->value(QStringLiteral("id")) == id);
    changed = plan; changed.add.front().version = "2-2"; CHECK(different(changed));
    changed = plan; changed.add.front().sha256 = std::string(64,'c'); CHECK(different(changed));
    changed = plan; changed.add.front().previous_version = "1-2"; CHECK(different(changed));
    changed = plan; changed.add.front().repository = "other"; CHECK(different(changed));
    changed = plan; changed.add.front().architecture = "x86_64_v3"; CHECK(different(changed));
    changed = plan; changed.question_mask = 1; CHECK(different(changed));
    CHECK(exactPlan(changed,conf,installed)->value(QStringLiteral("needs_attention")).toBool());
    changed = plan; changed.remove.push_back({"old","1-1",false,true,"local","any","","1-1"});
    CHECK(different(changed));
    CHECK(exactPlan(changed,conf,installed)->value(QStringLiteral("needs_attention")).toBool());
    CHECK(exactPlan(plan,sha256("changed"),installed)->value(QStringLiteral("id")) != id);
    CHECK(exactPlan(plan,conf,sha256("changed"))->value(QStringLiteral("id")) != id);
    changed = plan; changed.add.front().sha256.clear(); CHECK(!exactPlan(changed,conf,installed));
    changed = plan; changed.add.front().name = "bad\nname"; CHECK(!exactPlan(changed,conf,installed));
    changed = plan; changed.add.push_back(changed.add.front()); CHECK(!exactPlan(changed,conf,installed));
    changed = plan; changed.add.front().previous_version.clear(); CHECK(!exactPlan(changed,conf,installed));
    CHECK(!exactPlan(plan,QStringLiteral("invalid"),installed));
    CHECK(exactPlan({},conf,installed));
    std::cout << "AYUSOS_EXACT_REPOSITORY_PLAN_PASS\n";
}
