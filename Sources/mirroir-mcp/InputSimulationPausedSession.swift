/*
 * Copyright 2026 Async-IO.org
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy of
 * the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations under
 * the License.
 */
// ABOUTME: Frees a paused session before input: escape plugins, waiting out a connect, restart as a last resort.
// ABOUTME: Reports when it freed a pause, so a point read on the paused screen is not sent to the phone.

import Foundation
import HelperLib

extension InputSimulation {
    // `freePausedSession` lives in InputSimulationAutoOpen.swift in this fork.

    /// Ensure the target is connected, first freeing it from any interruption
    /// (via the registered session-escape plugins) if needed, after launching a
    /// target that is not running (`launchIfNotRunning`). Returns nil when
    /// connected (possibly after freeing), or the state error when it still
    /// cannot accept input.
    func ensureConnected(tag: String) -> String? {
        connectingFreeingPause(tag: tag).error
    }

    /// `ensureConnected`, also saying whether it had to free a paused session.
    /// A point read on the paused screen means nothing once the phone is back,
    /// so the pointing preamble refuses rather than sending it.
    func connectingFreeingPause(tag: String) -> (error: String?, freedPause: Bool) {
        if EnvConfig.autoLaunch { launchIfNotRunning(tag: tag) }
        if let launchError = openMirroringIfNeeded(tag: tag) { return (launchError, false) }
        // An escape plugin frees the session with a real click, which would
        // lift a held touch, so a held touch leaves the paused state alone.
        var freedPause = false
        if !touchSession.isHeld, bridge.getState() == .paused {
            _ = freePausedSession(tag: tag)
            if let unlockError = pressConnectOnUnlockScreen(tag: tag) { return (unlockError, false) }
            // A Connect press leaves the window reading "Connecting to".
            waitForConnection(tag: tag)
            restartIfResumeFailed(tag: tag)
            freedPause = true
        }
        let error = checkMirroringConnected(tag: tag)
        return (error, freedPause && error == nil)
    }

    /// The answer to a pointing input whose point was read while the session was paused.
    static let resumedRefusal = "iPhone Mirroring was paused and is connected again now. "
        + "This input was not sent: its point was read on the paused screen. "
        + "Describe the screen, then retry."

    /// A plain "Connection Paused" that pressing Resume did not clear: quit and reopen
    /// iPhone Mirroring, which does (measured 2026-11-26, connected again in 4 s). Only
    /// that overlay: an interstitial that needs the user (iPhone in use, Mac locked) is
    /// left for them.
    func restartIfResumeFailed(tag: String) {
        guard bridge.getState() == .paused,
              let menuBridge = bridge as? MenuActionCapable,
              menuBridge.sessionBlock()?.move == .pressResume,
              let restartable = bridge as? any MirroringRestartable else { return }
        DebugLog.persist(tag, "Resume did not reconnect; restarting iPhone Mirroring")
        var timing = MirroringRestart.Timing()
        timing.connectSeconds = 30
        let outcome = restartable.restart(timing: timing)
        DebugLog.persist(tag, outcome.message(targetName: bridge.targetName))
    }
}
