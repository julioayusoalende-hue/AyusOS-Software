// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <array>
#include <cstddef>
#include <string>
#include <utility>
#include <vector>

namespace ayusos {

// Graphical transaction policy (no filesystem, network or privilege handling).
// A plan id must identify a freshly computed, canonical complete plan, including
// source scopes and versions; it must never be based only on the tray's display
// rows. This policy does not itself authorize a privileged command.
enum class UpdateStage { Repositories, Aur, Flatpak };
enum class UpdatePhase { Idle, Preflight, Review, StageReview, Running, Verify, Complete, Blocked, Cancelled };
enum class Gate { NotChecked, Clear, NeedsAttention, Failed };
enum class Outcome { Success, Failed, Interrupted };

struct UpdatePlan {
    std::string id;
    bool freshAndComplete = false;
    bool repositories = false;
    bool aur = false;
    bool flatpak = false;
};
struct Preflight {
    Gate doctor = Gate::NotChecked;
    Gate cache = Gate::NotChecked;
    Gate archNews = Gate::NotChecked;
    Gate cachyNotice = Gate::NotChecked;
    Gate completePlan = Gate::NotChecked;
    // New/changed news and unsafe plans must be resolved outside the policy
    // and validated again; the ordinary approval cannot clear them.
    bool clear() const {
        return doctor == Gate::Clear && cache == Gate::Clear &&
            archNews == Gate::Clear && cachyNotice == Gate::Clear &&
            completePlan == Gate::Clear;
    }
};

class UpdateFlow {
public:
    UpdatePhase phase() const noexcept { return phase_; }
    bool hasStage() const noexcept { return index_ < stages_.size(); }
    const UpdateStage* stage() const noexcept {
        return hasStage() ? &stages_[index_] : nullptr;
    }
    bool attemptedChanges() const noexcept { return attempted_; }

    bool begin(UpdatePlan plan) {
        if (phase_ != UpdatePhase::Idle && phase_ != UpdatePhase::Complete &&
            phase_ != UpdatePhase::Blocked && phase_ != UpdatePhase::Cancelled)
            return false;
        reset();
        if (!plan.freshAndComplete || plan.id.empty()) {
            phase_ = UpdatePhase::Blocked;
            return false;
        }
        id_ = std::move(plan.id);
        if (plan.repositories) stages_.push_back(UpdateStage::Repositories);
        if (plan.aur) stages_.push_back(UpdateStage::Aur);
        if (plan.flatpak) stages_.push_back(UpdateStage::Flatpak);
        phase_ = stages_.empty() ? UpdatePhase::Complete : UpdatePhase::Preflight;
        return true;
    }

    bool preflight(const Preflight& result) {
        if (phase_ != UpdatePhase::Preflight) return false;
        if (!result.clear()) {
            phase_ = UpdatePhase::Blocked;
            return false;
        }
        phase_ = UpdatePhase::Review;
        return true;
    }

    // One ordinary acceptance of the proposed plan, not permission to accept
    // arbitrary substitutions, new package recipes, new permissions or prompts.
    bool accept(const std::string& planId) {
        if (phase_ != UpdatePhase::Review || planId != id_) return false;
        phase_ = UpdatePhase::StageReview;
        return true;
    }

    // A stage-specific preparation/verification refreshes the real second-stage
    // plan after each preceding transaction. An AUR stage additionally needs
    // exact reviewed checkouts, not a package name or an old display row.
    // Flatpak permission changes and repository removals likewise require
    // the relevant review before launch. The runner must enforce those facts.
    bool launch(UpdateStage candidate, const std::string& planId,
                bool stagePlanStillMatches, Gate stageSafety) {
        if (phase_ != UpdatePhase::StageReview || !hasStage() ||
            candidate != stages_[index_] || planId != id_) return false;
        if (!stagePlanStillMatches || stageSafety == Gate::Failed) {
            failOrVerify();
            return false;
        }
        if (stageSafety != Gate::Clear) return false;
        attempted_ = true;
        phase_ = UpdatePhase::Running;
        return true;
    }

    // No next stage after a failed or interrupted transaction. Always verify
    // actual system state after any attempted changes, even on failure.
    bool finishStage(UpdateStage candidate, Outcome outcome) {
        if (phase_ != UpdatePhase::Running || !hasStage() ||
            candidate != stages_[index_]) return false;
        if (outcome != Outcome::Success) {
            failOrVerify();
            return true;
        }
        ++index_;
        phase_ = hasStage() ? UpdatePhase::StageReview : UpdatePhase::Verify;
        return true;
    }

    // A cancelled pending stage may follow earlier successful changes.
    // Never use this to terminate a running pacman process.
    bool cancel() {
        if (phase_ != UpdatePhase::Preflight && phase_ != UpdatePhase::Review &&
            phase_ != UpdatePhase::StageReview) return false;
        cancelled_ = true;
        phase_ = attempted_ ? UpdatePhase::Verify : UpdatePhase::Cancelled;
        return true;
    }

    bool verified(bool allChecksConfirmed) {
        if (phase_ != UpdatePhase::Verify) return false;
        if (!allChecksConfirmed || failed_) phase_ = UpdatePhase::Blocked;
        else phase_ = cancelled_ ? UpdatePhase::Cancelled : UpdatePhase::Complete;
        return true;
    }

private:
    void failOrVerify() {
        failed_ = true;
        phase_ = attempted_ ? UpdatePhase::Verify : UpdatePhase::Blocked;
    }
    void reset() {
        id_.clear();
        stages_.clear();
        index_ = 0;
        attempted_ = failed_ = cancelled_ = false;
        phase_ = UpdatePhase::Idle;
    }

    UpdatePhase phase_ = UpdatePhase::Idle;
    std::string id_;
    std::vector<UpdateStage> stages_;
    std::size_t index_ = 0;
    bool attempted_ = false;
    bool failed_ = false;
    bool cancelled_ = false;
};
}
