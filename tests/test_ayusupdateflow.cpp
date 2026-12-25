// SPDX-License-Identifier: GPL-3.0-or-later
#include "ayusupdateflow.hpp"
#include <iostream>
#include <cstdlib>

using namespace ayusos;
#define CHECK(expression) do { if (!(expression)) { std::cerr << __LINE__ << ": " #expression "\n"; std::exit(1); } } while (false)

static constexpr Preflight clear{Gate::Clear, Gate::Clear, Gate::Clear, Gate::Clear, Gate::Clear};
static const UpdatePlan all{"immutable-plan-1", true, true, true, true};

int main() {
    // Invalid/stale plans and partial reports never enable package changes.
    {
        UpdateFlow f;
        CHECK(!f.begin({"",true,true,false,false}));
        CHECK(f.phase() == UpdatePhase::Blocked);
        CHECK(!f.begin({"x",false,true,false,false}));
        CHECK(!f.accept("x"));
        CHECK(!f.launch(UpdateStage::Repositories,"x",true,Gate::Clear));
    }
    // A verified, empty plan is the only fast-path to complete.
    {
        UpdateFlow f;
        CHECK(f.begin({"empty-plan",true,false,false,false}));
        CHECK(f.phase() == UpdatePhase::Complete && !f.attemptedChanges());
    }
    // Each safety gate is required, including both independent news sources.
    for (int i=0; i<5; ++i) {
        for (auto gate : {Gate::NotChecked, Gate::NeedsAttention, Gate::Failed}) {
            UpdateFlow f;
            CHECK(f.begin(all));
            auto p=clear;
            std::array<Gate*,5> gates{&p.doctor,&p.cache,&p.archNews,&p.cachyNotice,&p.completePlan};
            *gates.at(static_cast<std::size_t>(i))=gate;
            CHECK(!f.preflight(p));
            CHECK(f.phase()==UpdatePhase::Blocked);
            CHECK(!f.accept(all.id));
        }
    }
    // Normal path has one common acceptance, and no stage may start without
    // its fresh safety result. AUR review may require explicit intervention.
    {
        UpdateFlow f;
        CHECK(f.begin(all) && f.preflight(clear));
        CHECK(!f.accept("different-plan"));
        CHECK(f.accept(all.id));
        CHECK(!f.begin(all)); // concurrent update
        CHECK(!f.launch(UpdateStage::Flatpak,all.id,true,Gate::Clear));
        CHECK(!f.launch(UpdateStage::Repositories,all.id,true,Gate::NotChecked));
        CHECK(f.launch(UpdateStage::Repositories,all.id,true,Gate::Clear));
        CHECK(!f.cancel()); // never kill pacman
        CHECK(!f.finishStage(UpdateStage::Aur,Outcome::Success));
        CHECK(f.finishStage(UpdateStage::Repositories,Outcome::Success));
        CHECK(!f.launch(UpdateStage::Aur,all.id,true,Gate::NeedsAttention));
        CHECK(f.phase()==UpdatePhase::StageReview);
        CHECK(f.launch(UpdateStage::Aur,all.id,true,Gate::Clear));
        CHECK(f.finishStage(UpdateStage::Aur,Outcome::Success));
        CHECK(f.launch(UpdateStage::Flatpak,all.id,true,Gate::Clear));
        CHECK(f.finishStage(UpdateStage::Flatpak,Outcome::Success));
        CHECK(f.phase()==UpdatePhase::Verify);
        CHECK(f.verified(true) && f.phase()==UpdatePhase::Complete);
    }
    // Unexpected change between preview and transaction fails closed.
    {
        UpdateFlow f;
        CHECK(f.begin(all) && f.preflight(clear) && f.accept(all.id));
        CHECK(!f.launch(UpdateStage::Repositories,all.id,false,Gate::Clear));
        CHECK(f.phase()==UpdatePhase::Blocked && !f.attemptedChanges());
    }
    // No automatic continuation after error, including if postcheck succeeds.
    for (auto outcome : {Outcome::Failed, Outcome::Interrupted}) {
        UpdateFlow f;
        CHECK(f.begin(all) && f.preflight(clear) && f.accept(all.id));
        CHECK(f.launch(UpdateStage::Repositories,all.id,true,Gate::Clear));
        CHECK(f.finishStage(UpdateStage::Repositories,outcome));
        CHECK(!f.launch(UpdateStage::Aur,all.id,true,Gate::Clear));
        CHECK(f.verified(true) && f.phase()==UpdatePhase::Blocked);
    }
    // A failure in later preparation also triggers verification of prior changes.
    {
        UpdateFlow f;
        CHECK(f.begin(all) && f.preflight(clear) && f.accept(all.id));
        CHECK(f.launch(UpdateStage::Repositories,all.id,true,Gate::Clear));
        CHECK(f.finishStage(UpdateStage::Repositories,Outcome::Success));
        CHECK(!f.launch(UpdateStage::Aur,all.id,false,Gate::Clear));
        CHECK(f.phase()==UpdatePhase::Verify && f.verified(true));
        CHECK(f.phase()==UpdatePhase::Blocked);
    }
    // Flatpak-only configuration; if final verification cannot confirm state,
    // a successful subprocess is not enough to claim up to date.
    {
        UpdateFlow f;
        CHECK(f.begin({"flatpak",true,false,false,true}));
        CHECK(f.preflight(clear) && f.accept("flatpak"));
        CHECK(f.launch(UpdateStage::Flatpak,"flatpak",true,Gate::Clear));
        CHECK(f.finishStage(UpdateStage::Flatpak,Outcome::Success));
        CHECK(f.verified(false) && f.phase()==UpdatePhase::Blocked);
    }
    // User refusal before installation is harmless; after any installation it
    // must verify changes rather than display "all updated".
    {
        UpdateFlow f;
        CHECK(f.begin(all) && f.preflight(clear) && f.cancel());
        CHECK(f.phase()==UpdatePhase::Cancelled && !f.attemptedChanges());
        CHECK(f.begin(all) && f.preflight(clear) && f.accept(all.id));
        CHECK(f.launch(UpdateStage::Repositories,all.id,true,Gate::Clear));
        CHECK(f.finishStage(UpdateStage::Repositories,Outcome::Success));
        CHECK(f.cancel() && f.phase()==UpdatePhase::Verify && f.verified(true));
        CHECK(f.phase()==UpdatePhase::Cancelled && f.attemptedChanges());
    }
    std::cout << "AYUSOS_UPDATE_FLOW_POLICY_PASS\n";
}
