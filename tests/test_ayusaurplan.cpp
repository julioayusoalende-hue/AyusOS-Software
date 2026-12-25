// SPDX-License-Identifier: GPL-3.0-or-later
#include "ayusaurplan.hpp"
#include <iostream>
#include <cstdlib>

using namespace ayusos;
#define CHECK(expression) do { if (!(expression)) { std::cerr << __LINE__ << ": " #expression "\n"; std::exit(1); } } while(false)

int main() {
    const auto commit=QString(40,u'a');
    const auto tree=QString(64,u'b');
    const ReviewedAurRecipe app{QStringLiteral("example"),QStringLiteral("example"),QStringLiteral("1-1"),
        QStringLiteral("2-1"),QStringLiteral("2-1"),commit,tree,{QStringLiteral("dep")},false};
    const ReviewedAurRecipe dep{QStringLiteral("dep"),QStringLiteral("dep"),QString(),
        QStringLiteral("1-1"),QStringLiteral("1-1"),commit,tree,{},false};
    const auto baseline=reviewedAurIdentity({app,dep});
    CHECK(baseline);
    CHECK(reviewedAurIdentity({dep,app})->value(QStringLiteral("id"))==baseline->value(QStringLiteral("id")));
    CHECK(!reviewedAurIdentity({app})); // dependency not reviewed
    CHECK(!reviewedAurIdentity({app,dep,dep}));
    auto changed=app;
    changed.treeDigest=QString(64,u'c');
    CHECK(reviewedAurIdentity({changed,dep})->value(QStringLiteral("id"))!=baseline->value(QStringLiteral("id")));
    changed=app; changed.checkoutVersion=QStringLiteral("2-2");
    CHECK(!reviewedAurIdentity({changed,dep})); // different recipe version
    changed=app; changed.commit=QStringLiteral("short");
    CHECK(!reviewedAurIdentity({changed,dep}));
    changed=app; changed.tracksMovingSource=true;
    const auto vcs=reviewedAurIdentity({changed,dep});
    CHECK(vcs && vcs->value(QStringLiteral("moving_source")).toBool());
    CHECK(vcs->value(QStringLiteral("id"))!=baseline->value(QStringLiteral("id")));
    CHECK(!reviewedAurIdentity({}));
    std::cout << "AYUSOS_AUR_REVIEW_IDENTITY_PASS\n";
}
