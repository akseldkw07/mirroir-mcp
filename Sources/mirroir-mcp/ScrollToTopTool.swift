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
// ABOUTME: Registers the scroll_to_top MCP tool: back to the top of the current list, verified.
// ABOUTME: The work is in ScrollToTop; this file only parses arguments and formats the result.

import Foundation
import HelperLib

extension MirroirMCP {
    static func registerScrollToTopTool(server: MCPServer, registry: TargetRegistry) {
        server.registerTool(MCPToolDefinition(
            name: "scroll_to_top",
            description: """
                Scroll the current list on the mirrored iPhone back to its top by tapping \
                the status-bar clock. Taps are sometimes lost, so it taps until two taps in \
                a row change nothing (up to 4 taps). The result says whether the top was \
                verified and whether the screen moved.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { args in
                let ctx: TargetContext
                switch registry.resolveForTool(args) {
                case .resolved(let resolved): ctx = resolved
                case .refused(let refusal): return refusal
                }
                // Opens iPhone Mirroring if it isn't running (the window lookup below needs it).
                if let error = ctx.input.prepareTarget(tag: "scroll_to_top") { return .error(error) }
                guard let window = ctx.bridge.getWindowInfo() else {
                    return .error("Target '\(ctx.name)' window not found")
                }
                let outcome = ScrollToTop.run(input: ctx.input, capture: ctx.capture,
                                              windowSize: window.size)
                if case .failed(let error) = outcome { return .error(error) }
                return .text(ScrollToTop.message(outcome) ?? "")
            }
        ))
    }
}
